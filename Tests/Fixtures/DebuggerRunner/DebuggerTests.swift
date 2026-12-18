// Run only against the Swift child created by this test. No external PID input.
import Foundation

#if DEBUG
    import InkfallCaptureCore
    import InkfallCaptureLLDB

    private func output(_ args: String...) throws -> String {
        String(decoding: try discoveryOutput(["/usr/bin/xcrun"] + args, checking: args[0]), as: UTF8.self)
    }

    private func sites(for file: URL, plan: CapturePlan?) throws -> CaptureSites {
        let uuid = try output("dwarfdump", "--uuid", file.path).split(separator: " ")[1]
            .replacingOccurrences(of: "-", with: "").uppercased()
        let symbols = try output("nm", file.path).split(separator: "\n")
        func symbol(_ name: String) -> UInt64 {
            let matches = symbols.filter { $0.contains(name) }
            precondition(matches.count == 1)
            return UInt64(matches[0].prefix(16), radix: 16)!
        }
        let base = symbol("__mh_execute_header")
        let caller = plan == nil ? "expectedCaller" : "liveKitCaller"
        let callee = plan == nil ? "mockReceive" : "_objc_msgSend$data"
        let code = try output("otool", "-tvV", file.path)
        let function = code.components(separatedBy: "\n").drop(while: {
            !$0.contains(caller) || !$0.hasSuffix(":")
        }).dropFirst().prefix(while: { !$0.hasSuffix(":") })
        let calls = function.filter { $0.contains("\tbl\t") && $0.contains(callee) }
        guard calls.count == 1, let pc = UInt64(calls[0].prefix(16), radix: 16) else {
            throw CaptureError("could not identify unique test call")
        }
        let getter: ImageSite
        if let plan {
            getter = CaptureSites(plan).getter
            if plan.appUUID == "3B000574FA693903917C3B52D1965A80",
                plan.frameworkUUID == "15DB18B42AF6A7E995C76F75FABD257A"
            {
                precondition(plan.getterOffset == 0x1637fc && plan.callerOffset == 0xbd23e8)
            }
        } else {
            getter = ImageSite(path: file, uuid: uuid, offset: symbol("mockReceive") - base)
        }
        let meter = MeterSites(
            update: symbol("_fixtureMaterialUpdate") - base,
            store: symbol("_fixtureSpeakingStore") - base)
        return CaptureSites(
            getter: getter, caller: ImageSite(path: file, uuid: uuid, offset: pc + 4 - base),
            meter: meter)
    }

    private func packets(_ mode: String) -> [Data] {
        func ready(_ id: String, _ text: String) -> String {
            #"{"op":"ready","command_id":"\#(id)","command":{"type":"computer.ink","tool":"text1","text":"\#(text)"}}"#
        }
        func batch(_ entry: String) -> Data { Data(#"{"type":"computer.commands","updates":[\#(entry)]}"#.utf8) }
        let wrong = batch(ready("skip", "wrong caller"))
        if mode.hasPrefix("voice") {
            return [batch(ready("first", "Before")), wrong, batch(ready("last", "After"))]
        }
        if mode == "study" {
            let request =
                #"{"type":"memory.update","update":{"upsert_tasks":[{"id":"private-id","source":"typed","request":"private prompt"}]}}"#
            return [
                Data(request.utf8), wrong, Data(request.utf8),
                batch(#"{"op":"delta","command_id":"private","append":"text1:Hello. "}"#),
                batch(ready("private", "Hello. A second sentence.")),
            ]
        }
        if mode == "livekit" {
            let first = batch(ready("a", "At limit"))
            let other = batch(ready("b", "Too big"))
            return [
                Data(repeating: 32, count: CapturePacket.limit - first.count) + first, wrong,
                other + Data(repeating: 32, count: CapturePacket.limit + 1 - other.count),
                batch(ready("c", "Still here — ✓")),
            ]
        }
        let invalid = ready("secret", "private") + #",{"command_id":3,"op":"ready","command":false}"#
        let first = mode == "invalid" ? batch(invalid) : Data(#"{"type":"session.created"}"#.utf8)
        return [
            first, wrong,
            batch(#"{"command_id":"c","op":"begin","command_type":"computer.ink"}"#),
            batch(#"{"command_id":"c","op":"delta","append":"Private"}"#),
            batch(#"{"command_id":"c","op":"cancelled"}"#),
            batch(ready("c", "Private")),
            batch(#"{"command_id":"m","op":"begin","command_type":"computer.ink"}"#),
            batch(#"{"command_id":"m","op":"delta","append":"Mock "}"#),
            batch(#"{"command_id":"m","op":"delta","append":"response."}"#),
            batch(ready("m", "Mock response.")), batch(ready("m", "Mock response.")),
        ]
    }

    private func checkPackets() throws {
        for (registers, skip) in [
            (["lr": UInt64(99)], true), (["lr": 1, "x3": 0], true),
            (["lr": 1, "x3": UInt64(CapturePacket.limit + 1)], true), ([:], false),
            (["lr": 1], false), (["lr": 1, "x3": 3, "x2": 0], false),
        ] {
            let packet = CapturePacket.read(
                expected: 1, register: { registers[$0] ?? $1 },
                copy: { _, _ in fatalError("unexpected read") })
            switch packet {
            case .invalid: precondition(!skip)
            case .skip: precondition(skip)
            case .bytes: fatalError("unexpected payload")
            }
        }
        let invalid = Pipeline(options: CaptureOptions(), stdout: { _ in fatalError("leaked queued line") })
        invalid.submit(nil)
        invalid.submit(packets("normal").last!)
        do {
            try invalid.finish()
            fatalError("accepted unreadable packet")
        } catch { precondition(error.localizedDescription.contains("unreadable event")) }
        let broken = Pipeline(options: CaptureOptions(), stdout: { _ in throw CaptureError("broken") })
        broken.submit(packets("normal").last!)
        do {
            try broken.finish()
            fatalError("ignored broken output")
        } catch { precondition(error.localizedDescription.contains("output pipe closed")) }
    }

    // Force the child to complete its callbacks before releasing the decoder or
    // either output sink. The debugger cannot make progress if any is inline.
    private final class TestIO: @unchecked Sendable {
        let mode: String
        let released = DispatchGroup()
        let start = DispatchSemaphore(value: 0)
        let outputBlocked = DispatchSemaphore(value: 0)
        let traceBlocked = DispatchSemaphore(value: 0)
        var replies: [Data] = []
        var logs: [String] = []

        init(_ mode: String) {
            self.mode = mode
            released.enter()
        }

        func receive(_ data: Data) {
            if mode == "sinks" {
                outputBlocked.signal()
                precondition(released.wait(timeout: .now() + 6) == .success)
            }
            replies.append(data)
        }

        func log(_ data: Data) {
            let line = String(decoding: data, as: UTF8.self)
            logs.append(line)
            if line.hasPrefix("listening to Skydive") { start.signal() }
            if mode == "sinks" && line.contains("update trace:") {
                traceBlocked.signal()
                precondition(released.wait(timeout: .now() + 6) == .success)
            }
        }
    }

    private final class MutableBox<Value>: @unchecked Sendable {
        var value: Value
        init(_ value: Value) { self.value = value }
    }

    private func expect(
        _ line: String, from file: FileHandle, during phase: String, timeout: Int32 = 5000
    ) throws {
        // The stall test delivers SIGUSR1. An interrupted wait must neither
        // count as a timeout nor start a fresh timeout.
        let deadline = DispatchTime.now() + .milliseconds(Int(timeout))
        var pollfd = pollfd(fd: file.fileDescriptor, events: Int16(POLLIN), revents: 0)
        while true {
            let now = DispatchTime.now()
            guard now < deadline else { break }
            let remaining = deadline.uptimeNanoseconds - now.uptimeNanoseconds
            let result = poll(&pollfd, 1, Int32((remaining + 999_999) / 1_000_000))
            if result == 0 { break }
            if result < 0 {
                if errno == EINTR { continue }
                let reason = String(cString: strerror(errno))
                throw CaptureError("fixture poll failed during \(phase): \(reason)")
            }
            guard file.availableData == Data(line.utf8) else {
                throw CaptureError("unexpected fixture reply during \(phase)")
            }
            return
        }
        throw CaptureError("fixture timed out during \(phase)")
    }

    private let defaultModes = [
        "normal", "study", "voice", "voice-idle", "voice-echo", "voice-finished",
        "voice-revoked", "voice-missing", "voice-invalid", "voice-flood", "voice-backlog",
        "parser", "sinks", "invalid", "overflow", "stall", "watchdog", "setup", "cancel",
        "preflight", "unarmed", "idle",
    ]

    @main
    enum DebuggerTests {
        static func main() {
            // Match InkfallCapture so a closed pipe surfaces as a write error.
            signal(SIGPIPE, SIG_IGN)
            let modes = CommandLine.arguments.count > 1 ? Array(CommandLine.arguments.dropFirst()) : defaultModes
            do {
                if modes.contains("--app") {
                    guard modes.count == 3, modes[0] == "livekit", modes[1] == "--app", !modes[2].isEmpty else {
                        throw CaptureError("usage: InkfallDebuggerTests livekit --app /path/to/Skydive.app")
                    }
                    try run(mode: "livekit", app: URL(fileURLWithPath: modes[2]))
                    return
                }
                if let invalid = modes.first(where: { $0 != "livekit" && !defaultModes.contains($0) }) {
                    throw CaptureError("unknown fixture mode: \(invalid)")
                }
                if modes.count == 1 {
                    try run(mode: modes[0])
                    return
                }
                // A second LLDB initialization in one process can register Swift
                // compiler classes twice. Match the one-session capture process.
                for mode in modes {
                    let runner = Process()
                    runner.executableURL = Bundle.main.executableURL
                    runner.arguments = [mode]
                    try runner.run()
                    runner.waitUntilExit()
                    guard runner.terminationReason == .exit, runner.terminationStatus == 0 else {
                        throw CaptureError("fixture \(mode) failed (\(runner.terminationStatus))")
                    }
                }
            } catch {
                fputs("debugger fixture failed: \(error)\n", stderr)
                exit(1)
            }
        }

        static func run(
            mode: String,
            app: URL = URL(fileURLWithPath: "/Applications/ChatGPT.app/Contents/Resources/Skydive.app")
        ) throws {
            if mode == "normal" { try checkPackets() }
            // Only the verified framework comes from this bundle. LLDB still
            // attaches exclusively to the DebuggerFixture child below.
            let plan =
                mode == "livekit"
                ? try CapturePlan.discover(
                    executable: app.appendingPathComponent("Contents/MacOS/Skydive").resolvingSymlinksInPath()
                ) : nil
            let fixture = Bundle.main.executableURL!.deletingLastPathComponent()
                .appendingPathComponent("DebuggerFixture").resolvingSymlinksInPath()
            var locations = try sites(for: fixture, plan: plan)
            if mode == "voice-missing" {
                locations = CaptureSites(getter: locations.getter, caller: locations.caller)
            }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: dir) }
            let files = try packets(mode).enumerated().map { index, packet in
                let path = dir.appendingPathComponent(String(index))
                try packet.write(to: path)
                return path.path
            }
            let child = Process()
            let input = Pipe()
            let output = Pipe()
            let exited = DispatchSemaphore(value: 0)
            child.executableURL = fixture
            child.arguments = [plan?.framework.path ?? "mock"] + files
            child.environment = [:]
            child.standardInput = input
            child.standardOutput = output
            child.terminationHandler = { _ in exited.signal() }
            try child.run()
            defer { if child.isRunning { kill(child.processIdentifier, SIGKILL) } }
            let reader = output.fileHandleForReading
            let writer = input.fileHandleForWriting
            try expect("READY\n", from: reader, during: "child startup")
            let io = TestIO(mode)
            let voice = mode.hasPrefix("voice")
            let playback = Pipe()
            if voice && mode != "voice-idle" {
                try playback.fileHandleForWriting.write(contentsOf: Data([42, 0, 0, 0, 0, 0, 0, 0]))
                if mode == "voice-finished" {
                    // The whole utterance played between two normal debugger stops.
                    try playback.fileHandleForWriting.write(contentsOf: Data(count: 8))
                }
                if mode == "voice-backlog" {
                    try playback.fileHandleForWriting.write(contentsOf: Data(count: 512))
                }
            }
            defer { try? playback.fileHandleForWriting.close() }
            let pipeline = Pipeline(
                options: CaptureOptions(
                    trace: mode == "sinks" || mode == "invalid",
                    study: mode == "study",
                    voiceControl: voice ? playback.fileHandleForReading.fileDescriptor : nil),
                limit: mode == "overflow" ? 1 : 64,
                stdout: { io.receive($0) }, stderr: { io.log($0) })
            if ["parser", "invalid", "overflow"].contains(mode) {
                pipeline.beforeDecode = { precondition(io.released.wait(timeout: .now() + 6) == .success) }
            }
            var session = DebugSession(pipeline: pipeline)
            if mode == "voice-revoked" {
                let revoked = MutableBox(false)
                session.duringStop = {
                    guard !revoked.value else { return }
                    revoked.value = true
                    try! playback.fileHandleForWriting.write(contentsOf: Data(count: 8))
                }
            }
            let stallDetected = MutableBox(false)
            let interrupted = DispatchSemaphore(value: 0)
            signal(SIGUSR1, { _ in })
            let signalSource = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .global())
            signalSource.setEventHandler {
                if mode == "stall" { interrupted.signal() } else { pipeline.fail("unexpected watchdog intervention") }
            }
            if mode == "stall" {
                session.duringStop = {
                    if stallDetected.value { return }
                    stallDetected.value = interrupted.wait(timeout: .now() + 7) == .success
                    if !stallDetected.value { pipeline.fail("watchdog missed the suspended fixture") }
                    pipeline.cancel()
                }
            }
            signalSource.resume()
            defer { signalSource.cancel() }
            let control = DispatchGroup()
            let callbackError = MutableBox<Error?>(nil)
            let exercise = !["watchdog", "setup", "cancel", "preflight", "unarmed"].contains(mode)
            if exercise {
                DispatchQueue.global().async(group: control) {
                    defer {
                        io.released.leave()
                        pipeline.cancel()
                    }
                    guard io.start.wait(timeout: .now() + 8) == .success else {
                        pipeline.fail("fixture timed out waiting for debugger readiness")
                        return
                    }
                    if mode == "idle" { sleep(6) }
                    do {
                        try writer.write(contentsOf: Data(((voice ? mode : "send") + "\n").utf8))
                        try expect("DONE\n", from: reader, during: "callbacks", timeout: mode == "stall" ? 10000 : 5000)
                    } catch {
                        // An expected pipeline error must not mask a failed callback.
                        callbackError.value = error
                        pipeline.fail(error.localizedDescription)
                        return
                    }
                    if mode == "sinks" {
                        precondition(io.outputBlocked.wait(timeout: .now() + 2) == .success)
                        precondition(io.traceBlocked.wait(timeout: .now() + 2) == .success)
                    }
                }
            }
            var checks = 0
            do {
                // Match DebugSession.run. Once LLDB detaches there are no
                // more progress pulses, including during the resume check.
                let watchdog = try Watchdog(target: child.processIdentifier)
                defer { watchdog.stop() }
                try session.test(
                    child: child, sites: locations,
                    alive: {
                        checks += 1
                        return watchdog.running && !(mode == "watchdog" && checks > 4)
                            && !(mode == "setup" && checks > 2) && mode != "unarmed"
                    }, pulse: watchdog.pulse,
                    preflight: {
                        if mode == "preflight" { throw CaptureError("mapping failed") }
                        if mode == "cancel" { pipeline.cancel() }
                    })
            } catch { pipeline.fail(error.localizedDescription) }
            try pipeline.finishChecking(mode: mode)
            precondition(control.wait(timeout: .now() + 10) == .success)
            if let error = callbackError.value { throw error }
            let logs = io.logs.joined()
            if mode == "stall" {
                precondition(stallDetected.value && logs.contains("count=1 "))
            } else if !exercise {
                precondition(logs.contains("listening to Skydive") == (mode == "watchdog"))
                precondition(io.replies.isEmpty)
            } else if mode == "invalid" {
                precondition(io.replies.isEmpty && !logs.contains("private") && !logs.contains("update trace:"))
            } else if mode == "study" {
                let rows = try io.replies.map { try JSONSerialization.jsonObject(with: $0) as! [String: Any] }
                precondition(rows.count == 2 && rows[0]["type"] as? String == "sentence_study_command")
                precondition(rows[1]["type"] as? String == "sentence_study_summary" && rows[1]["requests"] as? Int == 1)
                let metric = rows[0]["after_colon"] as! [String: Any]
                precondition(metric["matches"] as? Bool == true && (metric["lead_ms"] as? Double ?? 0) > 0)
                let output = logs + String(decoding: io.replies.joined(), as: UTF8.self)
                precondition(
                    !output.contains("Hello") && !output.contains("private") && !output.contains("wrong caller"))
            } else if voice {
                let events = try io.replies.map { try JSONSerialization.jsonObject(with: $0) as! [String: Any] }
                precondition(events.compactMap { $0["text"] as? String } == ["Before", "After"])
                let kinds = events.compactMap { $0["type"] as? String }
                if mode == "voice" {
                    precondition(kinds == ["assistant_response", "voice_stop", "assistant_response"])
                    precondition(events[1]["playback"] as? Int == 42 && logs.contains("count=9 "))
                } else {
                    precondition(kinds == ["assistant_response", "assistant_response"])
                    let unavailable = ["voice-missing", "voice-invalid", "voice-flood", "voice-backlog"]
                    precondition(logs.contains("voice unavailable") == unavailable.contains(mode))
                    if mode == "voice-revoked" { precondition(logs.contains("count=4 ")) }
                    if mode == "voice-echo" { precondition(logs.contains("voice ambiguous")) }
                    if ["voice-idle", "voice-finished", "voice-backlog"].contains(mode) {
                        guard logs.contains("count=3 ") else {
                            throw CaptureError("Disabled meter caused extra stops. " + logs)
                        }
                    }
                }
            } else if mode != "overflow" {
                let events = try io.replies.map { try JSONSerialization.jsonObject(with: $0) as! [String: String] }
                if mode == "livekit" {
                    precondition(events.compactMap { $0["text"] } == ["At limit", "Still here — ✓"])
                } else {
                    precondition(
                        events.compactMap { $0["type"] } == [
                            "assistant_delta", "assistant_delta", "assistant_response",
                        ])
                    precondition(events.compactMap { $0["text"] } == ["Mock ", "response.", "Mock response."])
                    precondition(Set(events.compactMap { $0["id"] }).count == 1)
                }
                precondition(logs.contains("count=\(files.count) "))
            }
            // A detached child can complete all callbacks again without LLDB.
            try writer.write(contentsOf: Data("send\n".utf8))
            try expect("DONE\n", from: reader, during: "post-detach resume")
            try writer.write(contentsOf: Data("exit\n".utf8))
            precondition(exited.wait(timeout: .now() + 3) == .success && child.terminationStatus == 0)
            let report = io.logs.first { $0.contains("breakpoint handling") } ?? ""
            print("\(mode) passed", report.trimmingCharacters(in: .newlines))
        }
    }

    extension Pipeline {
        fileprivate func finishChecking(mode: String) throws {
            let expected = [
                "watchdog": "watchdog exited during capture", "setup": "watchdog exited during attach",
                "preflight": "mapping failed",
                "unarmed": "watchdog exited before attach", "invalid": "runtime event validation failed",
                "overflow": "capture queue overflowed",
            ][mode]
            do {
                try finish()
                precondition(expected == nil, "expected \(expected ?? "")")
            } catch {
                guard let expected, error.localizedDescription.contains(expected) else { throw error }
            }
        }
    }
#else
    // The production capture modules deliberately omit the fixture hooks.
    @main
    enum DebuggerTests {
        static func main() {
            fputs("Debugger fixtures require a debug build. Run swift run InkfallDebuggerTests.\n", stderr)
            exit(2)
        }
    }
#endif
