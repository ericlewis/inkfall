#if arch(arm64)
    import Foundation
    import InkfallCaptureCore
    import LLDBPublic

    // Used by the same debugger thread as the WebRTC tap. Breakpoint changes
    // are made only while Skydive is already stopped. Enabling one on a running
    // target can itself stall rendering.
    final class OrbMeter {
        private let input: Int32
        private let updatePC: UInt64
        private let storePC: UInt64
        private var update: lldb.SBBreakpoint
        private var store: lldb.SBBreakpoint
        private var window = VoiceWindow()
        private var threadID: UInt64?
        private var armed = false
        private var sampleNext = false
        private var recent: [UInt64] = []
        private var hits = 0
        private var bit: Bool?
        private var controls = [UInt64](repeating: 0, count: 33)
        private var changedPlayback = false
        private(set) var failed = false
        private(set) var observation: VoiceWindow.Observation?

        init?(target: inout lldb.SBTarget, base: UInt64, sites: MeterSites?, input: Int32) {
            guard let sites, sites.update < sites.store, sites.store < UInt64.max - base,
                fcntl(input, F_SETFL, O_NONBLOCK) == 0
            else { return nil }
            self.input = input
            updatePC = base + sites.update
            storePC = base + sites.store
            update = target.BreakpointCreateByAddress(updatePC)
            store = target.BreakpointCreateByAddress(storePC)
            update.SetEnabled(false)
            store.SetEnabled(false)
            guard update.IsValid(), store.IsValid(), update.GetNumLocations() == 1,
                store.GetNumLocations() == 1
            else {
                if update.IsValid() { _ = target.BreakpointDelete(update.GetID()) }
                if store.IsValid() { _ = target.BreakpointDelete(store.GetID()) }
                return nil
            }
        }

        // Take the newest complete command before inspecting any registers.
        // A whole utterance may have started and ended since the last stop.
        // A full buffer might leave a newer disarm unread. Fail closed instead.
        func beginStop() {
            changedPlayback = false
            let count = controls.withUnsafeMutableBytes { read(input, $0.baseAddress, $0.count) }
            if count < 0 && errno == EAGAIN { return }
            let stride = MemoryLayout<UInt64>.stride
            guard count > 0, count.isMultiple(of: stride), count / stride < controls.count else {
                failed = true
                return
            }
            let token = controls[count / stride - 1]
            if token != window.token {
                changedPlayback = true
                window.select(token)
                sampleNext = window.active
                threadID = nil
            }
        }

        func observe(_ id: UInt64, on thread: inout lldb.SBThread, at nanos: UInt64) {
            guard !failed, !changedPlayback, window.active,
                id == update.GetID() || id == store.GetID()
            else { return }
            // Bound overhead even if a future build updates its material every frame.
            recent.removeAll { nanos - $0 >= 1_000_000_000 }
            guard recent.count < 20, hits == 0 else {
                failed = true
                return
            }
            recent.append(nanos)
            hits += 1
            var frame = thread.GetFrameAtIndex(0)
            let currentThreadID = thread.GetThreadID()
            if id == update.GetID(), frame.GetPC() == updatePC, threadID == nil {
                threadID = currentThreadID
                sampleNext = true
            } else if id == store.GetID(), frame.GetPC() == storePC,
                threadID == nil || threadID == currentThreadID
            {
                var value = frame.FindRegister("x8")
                let flag = value.GetValueAsUnsigned(.max)
                guard flag <= 1 else {
                    failed = true
                    return
                }
                bit = flag == 1
                threadID = nil
                sampleNext = false
            } else {
                failed = true
            }
        }

        func advance(at nanos: UInt64) -> UInt64? {
            defer {
                hits = 0
                bit = nil
            }
            observation = nil
            var result: UInt64?
            if let bit {
                result = window.sample(bit, at: nanos)
                observation = window.observation
            } else if window.needsConfirmation(at: nanos) {
                sampleNext = true
            }
            let enabled = !failed && window.active
            if armed != enabled {
                update.SetEnabled(enabled)
                armed = enabled
            }
            if store.IsEnabled() != (enabled && sampleNext) { store.SetEnabled(enabled && sampleNext) }
            return failed ? nil : result
        }
    }
#endif
