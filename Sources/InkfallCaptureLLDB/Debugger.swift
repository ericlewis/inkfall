import Foundation
import InkfallCaptureCore

#if arch(arm64)
    import LLDBPublic
#endif

// Offsets belong to different images with independent ASLR slides.
package struct ImageSite {
    package let path: URL
    package let uuid: String
    package let offset: UInt64

    package init(path: URL, uuid: String, offset: UInt64) {
        self.path = path
        self.uuid = uuid
        self.offset = offset
    }

    #if arch(arm64)
        func resolve(in target: lldb.SBTarget) throws -> UInt64 {
            var target = target
            var result: UInt64?
            for index in 0..<target.GetNumModules() {
                let module = target.GetModuleAtIndex(index)
                guard let id = module.__GetUUIDStringUnsafe(),
                    String(cString: id).replacingOccurrences(of: "-", with: "").uppercased() == uuid
                else { continue }
                var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
                let count = Int(module.GetFileSpec().GetPath(&buffer, buffer.count))
                guard count > 0, count < buffer.count,
                    let name = String(validating: buffer.prefix(count).map(UInt8.init(bitPattern:)), as: UTF8.self),
                    URL(fileURLWithPath: name).resolvingSymlinksInPath().path == path.path
                else { continue }
                let base = module.GetObjectFileHeaderAddress().GetLoadAddress(target)
                guard result == nil, base != UInt64.max, offset < UInt64.max - base else {
                    throw CaptureError("invalid or ambiguous image address for \(path.lastPathComponent)")
                }
                result = base + offset
            }
            guard let result else {
                throw CaptureError("no loaded \(path.lastPathComponent) with verified path and UUID")
            }
            return result
        }
    #endif
}

package struct CaptureSites {
    package let getter: ImageSite
    package let caller: ImageSite
    package let meter: MeterSites?

    package init(_ plan: CapturePlan) {
        getter = ImageSite(path: plan.framework, uuid: plan.frameworkUUID, offset: plan.getterOffset)
        caller = ImageSite(path: plan.executable, uuid: plan.appUUID, offset: plan.callerOffset)
        meter = plan.meter
    }

    #if DEBUG
        package init(getter: ImageSite, caller: ImageSite, meter: MeterSites? = nil) {
            self.getter = getter
            self.caller = caller
            self.meter = meter
        }
    #endif
}

package enum CapturePacket {
    package static let limit = 256 * 1024
    case skip, invalid
    case bytes(Data)

    package static func read(
        expected: UInt64, register: (String, UInt64) -> UInt64,
        copy: (UInt64, Int) -> Data?
    ) -> CapturePacket {
        let caller = register("lr", 0)
        guard caller != 0 else { return .invalid }
        guard caller == expected else { return .skip }
        let count = register("x3", .max)
        guard count != .max else { return .invalid }
        guard count > 0 && count <= limit else { return .skip }
        let address = register("x2", 0)
        guard address != 0, let data = copy(address, Int(count)),
            data.count == count
        else { return .invalid }
        return .bytes(data)
    }

    #if arch(arm64)
        static func read(frame: lldb.SBFrame, process: inout lldb.SBProcess, expected: UInt64) -> CapturePacket {
            var frame = frame
            return read(
                expected: expected,
                register: { name, fallback in
                    var value = frame.FindRegister(name)
                    return value.GetValueAsUnsigned(fallback)
                },
                copy: { address, count in
                    var data = Data(count: count)
                    var error = lldb.SBError()
                    let size = data.withUnsafeMutableBytes { bytes in
                        process.ReadMemory(address, bytes.baseAddress, count, &error)
                    }
                    return size == count && error.Success() ? data : nil
                })
        }
    #endif
}

package struct DebugSession {
    package let pipeline: Pipeline
    #if DEBUG
        package var duringStop: (() -> Void)?
    #endif

    package init(pipeline: Pipeline) {
        self.pipeline = pipeline
    }

    package func run(pid: Int32, plan: CapturePlan) throws {
        if pipeline.shouldStop { return }
        let guardProcess = try Watchdog(target: pid)
        defer { guardProcess.stop() }
        try monitor(pid: pid, sites: CaptureSites(plan), alive: { guardProcess.running }, pulse: guardProcess.pulse) {
            try plan.verifyRunning(pid: pid)
        }
    }

    #if DEBUG
        // Test builds launch their own child and verify its executable. No
        // alternate target selection is compiled into the distributed helper.
        package func test(
            child: Process, sites: CaptureSites, alive: () -> Bool, pulse: () throws -> Void,
            preflight: () throws -> Void = {}
        ) throws {
            let pid = child.processIdentifier
            try monitor(pid: pid, sites: sites, alive: alive, pulse: pulse) {
                guard child.isRunning, getpid() != pid,
                    try executablePath(pid: pid).path == sites.caller.path.path
                else {
                    throw CaptureError("fixture identity changed")
                }
                try preflight()
            }
        }
    #endif

    private func monitor(
        pid: Int32, sites: CaptureSites, alive: () -> Bool, pulse: () throws -> Void,
        verify: () throws -> Void
    ) throws {
        #if arch(arm64)
            lldb.SBDebugger.Initialize()
            defer { lldb.SBDebugger.Terminate() }
            var debugger = lldb.SBDebugger.Create(false)
            defer { lldb.SBDebugger.Destroy(&debugger) }
            debugger.SetAsync(false)
            var target = debugger.CreateTarget(sites.caller.path.path)
            guard target.IsValid() else { throw CaptureError("could not create LLDB target") }
            var listener = debugger.GetListener()
            var error = lldb.SBError()
            if pipeline.shouldStop { return }
            guard alive() else { throw CaptureError("watchdog exited before attach") }
            try verify()
            if pipeline.shouldStop { return }
            guard alive() else { throw CaptureError("watchdog unavailable before attach") }

            try pulse()
            var process = target.AttachToProcessWithID(&listener, UInt64(pid), &error)
            guard error.Success(), process.IsValid() else {
                let reason = withExtendedLifetime(error) {
                    error.__GetCStringUnsafe().map { String(cString: $0) } ?? "unknown error"
                }
                throw CaptureError("LLDB attach failed: \(reason)")
            }
            defer {
                let state = process.GetState()
                if state != lldb.eStateExited && state != lldb.eStateDetached {
                    if !process.Detach().Success() { pipeline.fail("LLDB detach failed") }
                }
            }

            let attached = DispatchTime.now().uptimeNanoseconds
            if pipeline.shouldStop { return }
            guard alive() else { throw CaptureError("watchdog exited during attach") }
            let caller = try sites.caller.resolve(in: target)
            let getter = try sites.getter.resolve(in: target)
            if pipeline.shouldStop { return }
            guard alive() else { throw CaptureError("watchdog exited during setup") }
            let breakpoint = target.BreakpointCreateByAddress(getter)
            guard breakpoint.IsValid(), breakpoint.GetNumLocations() == 1 else {
                throw CaptureError("receive breakpoint did not resolve")
            }
            var meter = pipeline.voiceControl.flatMap {
                OrbMeter(target: &target, base: caller - sites.caller.offset, sites: sites.meter, input: $0)
            }
            var event = lldb.SBEvent()
            while listener.GetNextEvent(&event) { event = lldb.SBEvent() }
            if pipeline.shouldStop { return }
            debugger.SetAsync(true)
            guard process.Continue().Success() else { throw CaptureError("initial resume failed") }
            let elapsed = DispatchTime.now().uptimeNanoseconds - attached
            try pulse()
            pipeline.log("listening to Skydive PID \(pid)")
            if pipeline.voiceControl != nil && meter == nil { pipeline.log("inkfall: voice unavailable") }
            pipeline.log(String(format: "inkfall: attach to initial resume lower_bound_ms=%.3f", Double(elapsed) / 1e6))
            var metrics = PauseMetrics()
            defer { if metrics.count > 0 { pipeline.log(metrics.report) } }
            while !pipeline.shouldStop {
                try pipeline.checkDeadline()
                if !alive() {
                    let state = process.GetState()
                    if state == lldb.eStateExited || state == lldb.eStateDetached { break }
                    throw CaptureError("watchdog exited during capture")
                }
                event = lldb.SBEvent()
                guard listener.WaitForEvent(1, &event), lldb.SBProcess.EventIsProcessEvent(event) else {
                    if process.GetState() == lldb.eStateRunning { try pulse() }
                    continue
                }
                let state = process.GetState()
                if state == lldb.eStateExited || state == lldb.eStateDetached { break }
                if state == lldb.eStateCrashed { throw CaptureError("Skydive crashed, detaching") }
                guard state == lldb.eStateStopped,
                    lldb.SBProcess.GetStateFromEvent(event) == lldb.eStateStopped
                else { continue }

                let started = DispatchTime.now().uptimeNanoseconds
                meter?.beginStop()
                var packets: [Data?] = []
                for index in 0..<process.GetNumThreads() {
                    var thread = process.GetThreadAtIndex(Int(index))
                    let reason = thread.GetStopReason()
                    guard reason != lldb.eStopReasonSignal, reason != lldb.eStopReasonException else {
                        throw CaptureError("Skydive stopped on a signal or exception, detaching")
                    }
                    guard reason == lldb.eStopReasonBreakpoint, thread.GetStopReasonDataCount() > 0 else { continue }
                    let id = thread.GetStopReasonDataAtIndex(0)
                    guard id == breakpoint.GetID() else {
                        meter?.observe(id, on: &thread, at: started)
                        continue
                    }
                    let frame = thread.GetFrameAtIndex(0)
                    switch CapturePacket.read(frame: frame, process: &process, expected: caller) {
                    case .skip: break
                    case .invalid: packets.append(nil)
                    case .bytes(let bytes): packets.append(bytes)
                    }
                }
                let voiceStop = meter?.advance(at: started)
                #if DEBUG
                    duringStop?()
                #endif
                guard process.Continue().Success() || process.GetState() == lldb.eStateRunning else {
                    throw CaptureError("LLDB could not resume Skydive")
                }
                let resumed = DispatchTime.now().uptimeNanoseconds
                metrics.record(resumed - started)
                try pulse()
                for packet in packets { pipeline.submit(packet, at: resumed) }
                if meter?.failed == true {
                    meter = nil
                    pipeline.log("inkfall: voice unavailable")
                } else if let voiceStop {
                    pipeline.submitVoiceStop(voiceStop, at: started)
                } else if let observation = meter?.observation {
                    switch observation {
                    case .baseline: pipeline.log("inkfall: voice baseline")
                    case .candidate: pipeline.log("inkfall: voice candidate")
                    case .ambiguous: pipeline.log("inkfall: voice ambiguous")
                    }
                }
            }
        #else
            throw CaptureError("Live capture requires Apple silicon.")
        #endif
    }
}
