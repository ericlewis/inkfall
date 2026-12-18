import Foundation
import InkfallCore
import TestSupport
import Testing

// Run the real CLI from a private checkout with silent copies of TestHelper
// in place of its helpers. No live app, audio device, or API is used.
private let helpers = ["InkfallCapture", "SaySpeaker", "ElevenLabsSpeaker", "voca/speak"]
private let demo = #"{"type":"assistant_response","id":"test","text":"Hello"}"# + "\n"
private let config = #"{"type":"configure","tts":"say","voice":"","barge_in":true}"#
private let disable = #"{"type":"configure","tts":"say","voice":"","barge_in":false}"#
private let request = #"{"type":"request_started","id":"q1","source":"typed"}"#

private struct Call: Codable {
    let helper: String
    let pid: Int32
    let args: [String]
    let body: String

    func check(
        _ expected: String, _ options: [String], _ text: String = "",
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(
            helper == expected && args == options && body == text,
            "Unexpected \(helper) invocation", sourceLocation: sourceLocation)
    }
}

private final class Child {
    let process = Process()
    let input = Pipe()
    let output = Pipe()
    let errors = Pipe()
    private let done = DispatchSemaphore(value: 0)

    init(_ root: URL, _ args: [String], _ extra: [String: String]) throws {
        process.executableURL = root.appendingPathComponent(".build/inkfall")
        process.arguments = args
        process.currentDirectoryURL = root.deletingLastPathComponent()
        process.environment = [
            "TEST_DIRECTORY": root.path, "INKFALL_ADAPTER_DIR": root.appendingPathComponent("Adapters").path,
        ]
        .merging(extra) { _, value in value }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        process.terminationHandler = { [done] _ in done.signal() }
        try process.run()
    }

    func wait(_ expected: Int32 = 0, sourceLocation: SourceLocation = #_sourceLocation) {
        if done.wait(timeout: .now() + 5) == .timedOut {
            process.terminate()
            Issue.record("Launcher timed out for \(process.arguments ?? [])", sourceLocation: sourceLocation)
            return
        }
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(!message.contains("private-"), sourceLocation: sourceLocation)
        #expect(
            process.terminationStatus == expected,
            "Status \(process.terminationStatus) instead of \(expected) for \(process.arguments ?? []): \(message)",
            sourceLocation: sourceLocation)
    }
}

private func calls(_ root: URL) throws -> [Call] {
    let data = try Data(contentsOf: root.appendingPathComponent("calls"))
    return try data.split(separator: 10).map { try JSONDecoder().decode(Call.self, from: $0) }
}

// Discovery must never run an installed executable. This mock records the
// first launch and echoes its arguments and input without playing anything.
private func installAdapter(_ root: URL) throws -> URL {
    let files = FileManager.default
    let directory = root.appendingPathComponent("Adapters/sample")
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    let json = #"""
        {
          "version":1, "id":"sample", "name":"Sample",
          "models":[{"id":"small","name":"Small"}],
          "voices":[{"id":"kai","name":"Kai"},{"id":"lee","name":"Lee"}],
          "speed":{"min":0.8,"max":1.5}, "features":["dry-run","barge-in","stream"],
          "options":[{"id":"tone","name":"Tone","choices":[{"id":"clear","name":"Clear"},{"id":"soft","name":"Soft"}]}]
        }
        """#
    let program = #"""
        #!/bin/sh
        set -e
        test -z "$ELEVENLABS_API_KEY$API_SECRET$TEST_DIRECTORY"
        printf '%s\n' "$@" > "$(dirname "$0")/started"
        printf '%s\n' "$@"
        cat
        """#
    try Data(json.utf8).write(to: directory.appendingPathComponent("adapter.json"))
    let executable = directory.appendingPathComponent("speak")
    try Data(program.utf8).write(to: executable)
    try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    return directory
}

private func adapterControl(_ directory: URL, fallback: Bool = false) throws -> String {
    let engine = AdapterCatalog.installed("sample", in: directory.deletingLastPathComponent())!
    var command: [String: Any] = [
        "type": "configure", "tts": "sample", "voice": "lee",
        "barge_in": true, "settings": ["tone": "soft"], "revision": engine.revision!,
    ]
    if fallback { command["fallback_voice"] = "" }
    return String(decoding: try JSONSerialization.data(withJSONObject: command), as: UTF8.self)
}

private func fifo(_ path: URL) -> FileHandle {
    precondition(mkfifo(path.path, 0o600) == 0)
    let fd = open(path.path, O_RDWR | O_CLOEXEC)
    precondition(fd >= 0)
    return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
}

// The status pipe and the synthetic speaker's receipt pipe carry short,
// newline-delimited records. Never wait indefinitely for a missing event.
private final class Lines {
    let handle: FileHandle
    var pending = Data()

    init(_ handle: FileHandle) { self.handle = handle }

    func read() -> Data {
        while pending.firstIndex(of: 10) == nil {
            var fd = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
            precondition(poll(&fd, 1, 5000) > 0, "Timed out reading the menu fixture")
            let bytes = handle.availableData
            precondition(!bytes.isEmpty, "Unexpected EOF from the menu fixture")
            pending.append(bytes)
        }
        let end = pending.firstIndex(of: 10)!
        let line = pending[..<end]
        pending.removeSubrange(...end)
        return line
    }
}

private final class MenuSession {
    let root: URL
    let child: Child
    let status: Lines
    let events: FileHandle
    let receipts: Lines

    init(_ checkout: URL, fault: String = "") throws {
        let files = FileManager.default
        root = checkout.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("calls"))
        events = fifo(root.appendingPathComponent("events"))
        receipts = Lines(fifo(root.appendingPathComponent("spoken")))
        // Helpers sit beside the copied CLI, but this case has its own pipes.
        try files.createSymbolicLink(
            at: root.appendingPathComponent(".build"),
            withDestinationURL: checkout.appendingPathComponent(".build"))
        child = try Child(
            root, ["--unsafe-live", "--service", "--pid", "42"],
            ["TEST_SERVICE": "1", "TEST_FAULT": fault])
        status = Lines(child.output.fileHandleForReading)
    }

    func control(_ line: String, state: String = "listening") throws {
        try sendControl(line)
        try expect(state)
    }

    func sendControl(_ line: String) throws {
        try child.input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
    }

    func expect(_ expected: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let value = try JSONDecoder().decode([String: String].self, from: status.read())
        #expect(value == ["state": expected], sourceLocation: sourceLocation)
    }

    func send(_ lines: String...) throws {
        try events.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
    }

    func received(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) throws -> Call {
        let record = try JSONDecoder().decode(Call.self, from: receipts.read())
        #expect(record.body == text, "Service delivered the wrong event", sourceLocation: sourceLocation)
        return record
    }

    func awaitArm() throws {
        try send("fixture-read")
        _ = try received("armed")
    }

    func expectFailure(_ state: String = "player_error", code: Int32 = 1) throws {
        try expect(state)
        child.wait(code)
        let remaining = status.handle.readDataToEndOfFile()
        #expect(status.pending.isEmpty && remaining.isEmpty)
    }

    func end(_ how: String = "eof") throws {
        switch how {
        case "status":
            // Trigger a status write with the command pipe still open.
            try status.handle.close()
            try sendControl(disable)
        case "signal":
            #expect(kill(child.process.processIdentifier, SIGINT) == 0)
        default:
            try child.input.fileHandleForWriting.close()
        }
        child.wait()
        if how != "status" {
            let remaining = status.handle.readDataToEndOfFile()
            #expect(status.pending.isEmpty && remaining.isEmpty)
        }
        let children = try calls(root)
        #expect(children.filter { $0.helper == "InkfallCapture" }.count == 1)
        for child in children {
            #expect(kill(child.pid, 0) == -1 && errno == ESRCH, "Menu left a helper running")
        }
    }
}

private func makeCheckout(cliExecutable: String) throws -> URL {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent("Inkfall Tests \(UUID().uuidString)")
    let bin = root.appendingPathComponent(".build")
    try files.createDirectory(at: bin, withIntermediateDirectories: true)
    try files.copyItem(at: TestProducts.executable(cliExecutable), to: bin.appendingPathComponent("inkfall"))
    let helper = TestProducts.executable("TestHelper")
    for name in helpers {
        let path = bin.appendingPathComponent(name)
        try files.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: helper, to: path)
    }
    return root
}

@Suite("Launcher and Service", .serialized)
struct LauncherTests {
    @Test func launcher() throws {
        signal(SIGPIPE, SIG_IGN)
        let files = FileManager.default
        let root = try makeCheckout(cliExecutable: "inkfall")
        defer { try? files.removeItem(at: root) }

        @discardableResult
        func run(
            _ args: [String], _ expected: Int32 = 0, body: String = "",
            env: [String: String] = [:]
        ) throws -> (stdout: String, calls: [Call]) {
            try Data().write(to: root.appendingPathComponent("calls"))
            let child = try Child(root, args, env)
            try child.input.fileHandleForWriting.write(contentsOf: Data(body.utf8))
            try child.input.fileHandleForWriting.close()
            child.wait(expected)
            let output = child.output.fileHandleForReading.readDataToEndOfFile()
            let records = try calls(root)
            if expected == 2 { #expect(records.isEmpty, "Rejected flags started helpers") }
            return (String(decoding: output, as: UTF8.self), records)
        }

        let key = ["ELEVENLABS_API_KEY": "private-key"]
        for flag in ["--help", "-h"] {
            let help = try run([flag])
            #expect(help.stdout.contains("--no-barge-in") && help.calls.isEmpty)
        }
        for args in [
            [], ["--stdin", "--stdin"], ["--unsafe-live=false"], ["--stdin", "extra"],
            ["--stdin", "--mode"], ["--stdin", "--voice", "--dry-run"],
            ["--unsafe-live", "--mode", "other"], ["--unsafe-live", "--tts", "other"],
            ["--unsafe-live", "--tts", "none", "--mode", "stream"],
            ["--unsafe-live", "--tts", "voca", "--mode", "early"],
            ["--unsafe-live", "--tts", "elevenlabs", "--mode", "early", "--dry-run"],
            ["--unsafe-live", "--pipe", "--tts", "say"], ["--stdin", "--tts", "say", "--tts", "say"],
            ["--stdin", "--unsafe-live"], ["--stdin", "--pipe"], ["--stdin", "--pid", "5"],
            ["--stdin", "--barge-in"], ["--unsafe-live", "--pipe", "--no-barge-in"],
            ["--unsafe-live", "--pipe", "--dry-run"], ["--unsafe-live", "--tts", "none", "--voice", "Alex"],
            ["--model", "tiny", "--stdin"], ["--stdin", "--speed", "1"],
            ["--stdin", "--tts", "voca", "--model", "../micro"],
            ["--stdin", "--tts", "voca", "--voice", "Alex"],
            ["--stdin", "--tts", "voca", "--speed", "nan"],
            ["--stdin", "--tts", "voca", "--speed", "1.6"],
            ["--stdin", "--tts", "voca", "--mode", "stream"],
            ["--unsafe-live", "--pipe", "--model", "tiny"], ["--unsafe-live", "--pipe", "--speed", "1.1"],
            ["--service"], ["--stdin", "--service"], ["--unsafe-live", "--tts", "elevenlabs"],
            ["--unsafe-live", "--tts", "elevenlabs", "--voice", "abc"],
            ["--unsafe-live", "--tts", "elevenlabs", "--mode", "stream", "--dry-run"],
            ["--discover"], ["--discover", ""], ["--discover", "--unsafe-live"],
            ["--discover", "Skydive.app", "--pid", "42"], ["--unsafe-live", "--discover", "Skydive.app"],
        ] { try run(args, 2) }
        for pid in ["0", "+1", "01", "-42", "2147483648"] {
            try run(["--unsafe-live", "--pid", pid], 2)
        }
        for extra in [
            ["--model", "micro"], ["--speed", "1"], ["--service"], ["--pipe"], ["--no-barge-in"], ["--dry-run"],
            ["--mode", "complete"], ["--tts", "say"], ["--voice", "Alex"],
        ] {
            try run(["--unsafe-live", "--service"] + extra, 2)
        }
        try run(["--unsafe-live", "--tts", "elevenlabs"], 2, env: key)
        let cloud = ["--stdin", "--tts", "elevenlabs", "--dry-run"]
        for voice in ["", "a b", "../bad", "demo\n", "café", String(repeating: "x", count: 129)] {
            try run(cloud + ["--voice", voice], 2)
        }
        for voice in ["Demo_123-abc", String(repeating: "x", count: 128)] {
            try run(cloud + ["--voice", voice])
        }

        let dropIn = try installAdapter(root)
        let metadata = try run(["--list-engines", "--json"])
        let entries = try JSONSerialization.jsonObject(with: Data(metadata.stdout.utf8)) as! [[String: Any]]
        #expect(entries.count == 4 && entries.last?["source"] as? String == "drop-in")
        #expect(!files.fileExists(atPath: dropIn.appendingPathComponent("started").path))
        let adapter = ["--stdin", "--tts", "sample"]
        for extra in [
            ["--model", "missing"], ["--option", "color=blue"], ["--option", "tone=invalid"],
            ["--option", "tone=soft", "--option", "tone=soft"], ["--voice", "bad"],
            ["--speed", "1.6"], ["--option", "tone"], ["--option", "=empty"],
        ] {
            try run(adapter + extra, 2)
        }
        let settings = [
            "--mode", "stream", "--model", "small", "--voice", "lee",
            "--speed", "1.2", "--option", "tone=soft", "--no-barge-in", "--dry-run",
        ]
        let spoken = try run(
            adapter + settings, body: demo,
            env: ["ELEVENLABS_API_KEY": "private-key", "API_SECRET": "private-secret"])
        #expect(spoken.stdout == settings.joined(separator: "\n") + "\n" + demo)
        let defaults = try run(adapter, body: demo)
        #expect(defaults.stdout == "--mode\ncomplete\n--model\nsmall\n--voice\nkai\n--option\ntone=clear\n" + demo)
        try files.removeItem(at: dropIn)
        try run(adapter, 2)

        let list = try run(["--list-engines"])
        #expect(list.calls.isEmpty && list.stdout.contains("voca") && list.stdout.contains("sm3"))
        let voca = try run(["--stdin", "--tts", "voca", "--dry-run"], body: demo, env: key)
        voca.calls[0].check("voca/speak", ["--model", "tiny", "--voice", "a000", "--dry-run"], demo)
        let model = ["--model", "micro", "--voice", "sm3", "--speed", "1.1", "--no-barge-in"]
        let speech = try run(["--unsafe-live", "--tts", "voca"] + model, env: key)
        speech.calls[0].check("InkfallCapture", ["--unsafe-live"])
        speech.calls[1].check("voca/speak", model, demo)
        let player = root.appendingPathComponent(".build/voca/speak")
        let disabled = root.appendingPathComponent(".build/voca/disabled")
        try files.moveItem(at: player, to: disabled)
        let missing = try run(["--unsafe-live", "--tts", "voca"], 1)
        #expect(missing.calls.isEmpty, "Missing local model started capture")
        try files.moveItem(at: disabled, to: player)

        let discover = ["--discover", "/a test/Skydive.app"]
        let offline = try run(discover, env: key)
        #expect(offline.calls.count == 1)
        offline.calls[0].check("InkfallCapture", discover)
        let study = ["--unsafe-live", "--pid", "42", "--study-sentences"]
        let early = try run(["--unsafe-live", "--mode", "early", "--dry-run"])
        early.calls[0].check("InkfallCapture", ["--unsafe-live", "--early-sentences"])
        early.calls[1].check("SaySpeaker", ["--mode", "early", "--dry-run"], demo)
        let earlyPipe = try run(["--unsafe-live", "--mode", "early", "--pipe"])
        earlyPipe.calls[0].check("InkfallCapture", ["--unsafe-live", "--early-sentences"])
        let metrics = try run(study, env: key)
        #expect(metrics.calls.count == 1)
        metrics.calls[0].check("InkfallCapture", study)
        for flags in [["--pipe"], ["--dry-run"], ["--tts", "say"], ["--service"], ["--mode", "stream"]] {
            try run(study + flags, 2)
        }
        try run(["--stdin", "--study-sentences"], 2)
        let local = try run(["--stdin", "--dry-run"], body: "input")
        #expect(local.calls.count == 1)
        local.calls[0].check("SaySpeaker", ["--mode", "complete", "--dry-run"], "input")
        let voice = try run(
            [
                "--unsafe-live", "--mode", "stream", "--voice", "Test Voice",
                "--pid", "42", "--dry-run",
            ], env: key)
        voice.calls[0].check("InkfallCapture", ["--unsafe-live", "--pid", "42"])
        voice.calls[1].check("SaySpeaker", ["--mode", "stream", "--voice", "Test Voice", "--dry-run"], demo)
        for tts in ["say", "elevenlabs"] {
            let combo = try run(["--unsafe-live", "--tts", tts, "--no-barge-in", "--dry-run"], env: key)
            combo.calls[0].check("InkfallCapture", ["--unsafe-live"])
            let mode = tts == "say" ? ["--mode", "complete"] : []
            combo.calls[1].check(
                tts == "say" ? "SaySpeaker" : "ElevenLabsSpeaker",
                mode + ["--no-barge-in", "--dry-run"], demo)
        }
        for flags in [["--pipe"], ["--tts", "none"]] {
            let capture = try run(["--unsafe-live", "--pid", "42"] + flags, env: key)
            #expect(capture.calls.count == 1 && capture.stdout == demo)
            capture.calls[0].check("InkfallCapture", ["--unsafe-live", "--pid", "42"])
            let speaker = try run(["--stdin", "--no-barge-in"], body: capture.stdout)
            speaker.calls[0].check("SaySpeaker", ["--mode", "complete", "--no-barge-in"], demo)
        }
        let piped = try run(cloud, body: "sample", env: ["ELEVENLABS_VOICE_ID": "test-voice"])
        #expect(piped.calls.count == 1)
        piped.calls[0].check("ElevenLabsSpeaker", ["--voice", "test-voice", "--dry-run"], "sample")
        let remote = try run(
            ["--unsafe-live", "--tts", "elevenlabs", "--voice", "demo123"],
            env: ["ELEVENLABS_API_KEY": "private-key", "ELEVENLABS_VOICE_ID": "env"])
        remote.calls[0].check("InkfallCapture", ["--unsafe-live"])
        remote.calls[1].check("ElevenLabsSpeaker", ["--voice", "demo123"], demo)
        try run(["--unsafe-live"], 7, env: ["TEST_CAPTURE_STATUS": "7"])
        try run(["--unsafe-live"], 9, env: ["TEST_SPEAKER_STATUS": "9"])
        try run(["--unsafe-live"], 7, env: ["TEST_IDLE": "1"])
    }

    @Test func menuService() throws {
        signal(SIGPIPE, SIG_IGN)
        let files = FileManager.default
        let checkout = try makeCheckout(cliExecutable: "inkfall")
        defer { try? files.removeItem(at: checkout) }

        let playback = try MenuSession(checkout, fault: "playback")
        try playback.control(config)
        try playback.send(demo.trimmingCharacters(in: .newlines))
        try playback.expect("speaking")
        try playback.expect("quiet")
        try playback.end()

        // A reply can reach the player before the separate diagnostics pipe
        // announces readiness. Publish only the current state after listening.
        for finished in [false, true] {
            let delayed = try MenuSession(checkout, fault: "late-ready")
            try delayed.sendControl(config)
            let first = demo.trimmingCharacters(in: .newlines)
            try delayed.send(first)
            _ = try delayed.received(first)
            if finished {
                try delayed.send(request)
                _ = try delayed.received(request)
            }
            try delayed.send("ready")
            try delayed.expect("listening")
            if !finished {
                try delayed.expect("speaking")
                try delayed.send(request)
                try delayed.expect("quiet")
            }
            try delayed.control(disable)
            try delayed.end()
        }

        func line(_ i: Int) -> String {
            "{\"type\":\"assistant_response\",\"id\":\"line-\(i)\",\"text\":\"private-\(i)\"}"
        }
        let bad = try MenuSession(checkout)
        try bad.control(
            #"{"type":"configure","tts":"say","voice":"","barge_in":true,"api_key":"private-key"}"#,
            state: "error")
        bad.child.wait(1)
        let launched = try calls(bad.root)
        #expect(launched.isEmpty)

        for reason in ["status", "signal"] {
            let session = try MenuSession(checkout)
            try session.control(config)
            try session.send(line(1))
            _ = try session.received(line(1))
            try session.end(reason)
        }

        for invalid in [
            #"{"type":"configure","tts":"voca","voice":"am6","model":"other","barge_in":true}"#,
            #"{"type":"configure","tts":"voca","voice":"am6","barge_in":true,"api_key":"private-key"}"#,
            #"{"type":"configure","tts":"say","voice":"","model":"tiny","barge_in":true}"#,
            #"{"type":"configure","tts":"say","voice":"","revision":"forged","barge_in":true}"#,
            #"{"type":"configure","tts":"say","voice":"","fallback_voice":"--invalid","barge_in":true}"#,
            #"{"type":"configure","tts":"../../other","voice":"","barge_in":true}"#,
        ] {
            let rejected = try MenuSession(checkout)
            try rejected.control(invalid, state: "error")
            rejected.child.wait(1)
            let records = try calls(rejected.root)
            #expect(records.isEmpty)
        }

        // Neither a missing revision nor one issued for another installation can
        // start a player or attach the capture helper.
        let original = try installAdapter(checkout)
        let stale = try adapterControl(original)
        for control in [
            #"{"type":"configure","tts":"sample","voice":"lee","barge_in":true}"#,
            stale,
        ] {
            let rejected = try MenuSession(checkout)
            let directory = try installAdapter(rejected.root)
            try rejected.control(control, state: "error")
            rejected.child.wait(1)
            let records = try calls(rejected.root)
            #expect(records.isEmpty && !files.fileExists(atPath: directory.appendingPathComponent("started").path))
        }

        // Muting delays the next launch. Replace only the program in the interim
        // and confirm that unmuting revalidates the already accepted selection.
        let muted = try MenuSession(checkout)
        let directory = try installAdapter(muted.root)
        try muted.control(config)
        try muted.control(#"{"type":"stop_speaking"}"#, state: "muted")
        try muted.control(adapterControl(directory, fallback: true), state: "muted")
        let executable = directory.appendingPathComponent("speak")
        let bytes = try Data(contentsOf: executable)
        try bytes.write(to: executable, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        try muted.send(request)
        try muted.expect("error")
        muted.child.wait(1)
        #expect(!files.fileExists(atPath: directory.appendingPathComponent("started").path))

        // Install while connected. A new selection must reach the same capture
        // session, and a verbose adapter must not corrupt the status channel.
        let dynamic = try MenuSession(checkout)
        try dynamic.control(config)
        let plugin = try installAdapter(dynamic.root)
        try dynamic.control(adapterControl(plugin))
        let receipt = plugin.appendingPathComponent("started")
        for _ in 0..<100 where !files.fileExists(atPath: receipt.path) { usleep(10_000) }
        try dynamic.send(line(6))
        try dynamic.control(config)
        let argv = try String(contentsOf: receipt, encoding: .utf8)
        #expect(argv.contains("tone=soft") && argv.contains("lee"))
        try dynamic.end()

        let cloud = try MenuSession(checkout)
        try cloud.control(
            #"{"type":"configure","tts":"elevenlabs","voice":"voice-id","barge_in":true,"api_key":"private-key"}"#)
        try cloud.send(line(1))
        let remote = try cloud.received(line(1))
        remote.check("ElevenLabsSpeaker", ["--voice", "voice-id"], line(1))
        let micro = #"{"type":"configure","tts":"voca","model":"micro","voice":"am6","speed":1.2,"barge_in":true}"#
        try cloud.control(micro)
        try cloud.send(line(7))
        let selected = try cloud.received(line(7))
        selected.check("voca/speak", ["--model", "micro", "--voice", "am6", "--speed", "1.2"], line(7))
        try cloud.control(micro.replacingOccurrences(of: "true", with: "false"))
        try cloud.send(request, line(8))
        let kept = try cloud.received(line(8))
        #expect(kept.pid == selected.pid)
        try cloud.control(micro.replacingOccurrences(of: "micro", with: "tiny"))
        try cloud.send(line(9))
        let tiny = try cloud.received(line(9))
        #expect(tiny.pid != kept.pid && tiny.args.contains("tiny"))
        try cloud.control(config)
        try cloud.send(line(2))
        let local = try cloud.received(line(2))
        #expect(remote.pid != local.pid && local.helper == "SaySpeaker")
        try cloud.end()

        let session = try MenuSession(checkout)
        try session.control(config)
        try session.send(request, line(1))
        let first = try session.received(request)
        let one = try session.received(line(1))
        #expect(one.pid == first.pid)
        try session.control(disable)
        try session.send(request.replacingOccurrences(of: "q1", with: "q2"), line(2))
        let second = try session.received(line(2))
        #expect(second.pid == first.pid, "Barge-in toggle restarted the speaker")
        try session.control(#"{"type":"configure","tts":"say","voice":"Test Voice","barge_in":true}"#)
        try session.send(line(3))
        let changed = try session.received(line(3))
        #expect(changed.pid != first.pid && changed.args.contains("Test Voice"))
        try session.control(#"{"type":"stop_speaking"}"#, state: "muted")
        let next = #"{"type":"request_started","id":"q3","source":"spoken_summary"}"#
        try session.send(line(4), next, line(5))
        try session.expect("listening")
        let resumed = try session.received(next)
        let final = try session.received(line(5))
        #expect(resumed.pid != changed.pid && resumed.pid == final.pid)
        try session.end()
    }

    @Test func fallback() throws {
        signal(SIGPIPE, SIG_IGN)
        let files = FileManager.default
        let checkout = try makeCheckout(cliExecutable: "inkfall")
        defer { try? files.removeItem(at: checkout) }

        let primary = #"{"type":"configure","tts":"elevenlabs","voice":"demo","api_key":"private-key","barge_in":true}"#
        let enabled =
            #"{"type":"configure","tts":"elevenlabs","voice":"demo","api_key":"private-key","barge_in":false,"fallback_voice":"Test Voice"}"#
        let local = #"{"type":"configure","tts":"say","voice":"Test Voice","barge_in":false}"#
        let old = #"{"type":"assistant_response","id":"a","text":"old"}"#
        let fresh = #"{"type":"assistant_response","id":"b","text":"fresh"}"#

        // A valid selection with an unavailable interpreter fails at process launch.
        // Report the fallback once the capture helper reports that it is listening.
        let initial = try MenuSession(checkout)
        let directory = try installAdapter(initial.root)
        let executable = directory.appendingPathComponent("speak")
        try Data("#!/nonexistent/inkfall-test-interpreter\n".utf8).write(to: executable)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        try initial.control(adapterControl(directory, fallback: true), state: "fallback")
        try initial.control(config)
        try initial.send(request)
        try initial.received(request).check("SaySpeaker", ["--mode", "complete"], request)
        try initial.end()

        // Exiting successfully with the pipe still open is unexpected too.
        // The replacement never receives a prior line, stale key or disabled interrupt.
        for fault in ["cloud", "pipe"] {
            let menu = try MenuSession(checkout, fault: fault)
            try menu.control(primary)
            try menu.control(enabled)
            if fault == "pipe" { _ = try menu.received("closed") }
            try menu.send(old)
            if fault == "cloud" { _ = try menu.received(old) }
            try menu.expect("fallback")
            try menu.send(request, fresh)
            let fallback = try menu.received(fresh)
            fallback.check("SaySpeaker", ["--mode", "complete", "--voice", "Test Voice"], fresh)
            try menu.control(local)
            try menu.send(request, fresh)
            let acknowledged = try menu.received(fresh)
            #expect(fallback.pid == acknowledged.pid)
            try menu.control(#"{"type":"stop_speaking"}"#, state: "muted")
            try menu.send(old, request, fresh)
            try menu.expect("listening")
            let resumed = try menu.received(fresh)
            resumed.check("SaySpeaker", fallback.args, fresh)
            #expect(resumed.pid != fallback.pid)
            try menu.end()
            let children = try calls(menu.root)
            #expect(children.filter { $0.helper == "ElevenLabsSpeaker" }.count == 1)
        }

        let disabled = try MenuSession(checkout, fault: "both")
        try disabled.control(primary)
        try disabled.send(old)
        try disabled.expectFailure()
        let twice = try MenuSession(checkout, fault: "both")
        try twice.control(enabled)
        try twice.send(old)
        try twice.expect("fallback")
        try twice.send(fresh)
        try twice.expectFailure()
        let attempts = try calls(twice.root)
        #expect(attempts.filter { $0.helper == "SaySpeaker" }.count == 1)

        let capture = try MenuSession(checkout, fault: "capture")
        try capture.sendControl(enabled)
        try capture.expectFailure("error", code: 19)
        let children = try calls(capture.root)
        #expect(!children.contains { $0.helper == "SaySpeaker" })
    }

    @Test func voiceBargeIn() throws {
        signal(SIGPIPE, SIG_IGN)
        let files = FileManager.default
        // Only this private test copy uses simulated output hardware.
        let checkout = try makeCheckout(cliExecutable: "MockVoiceService")
        defer { try? files.removeItem(at: checkout) }

        let cloud =
            #"{"type":"configure","tts":"elevenlabs","voice":"demo","api_key":"private-key","barge_in":true,"voice_barge_in":true}"#
        let line = demo.trimmingCharacters(in: .newlines)
        for fault in ["voice-speaker", "voice-no-listener", "voice-route-change", "voice-recheck"] {
            let blocked = try MenuSession(checkout, fault: fault)
            try blocked.control(cloud)
            try blocked.send(line)
            try blocked.expect("speaking")
            let player = try blocked.received(line)
            if fault == "voice-route-change" || fault == "voice-recheck" {
                try blocked.awaitArm()
                if fault == "voice-recheck" {
                    // No notification. The final route check must still veto the stop.
                    try Data().write(to: blocked.root.appendingPathComponent("headphones-unplugged"))
                    try blocked.send("fixture-stop")
                }
                try blocked.send("fixture-zero", "fixture-stop")
            }
            try blocked.send("fixture-request-only", request)
            _ = try blocked.received("request-only")
            let handler = try blocked.received(request)
            #expect(player.pid == handler.pid)
            try blocked.expect("quiet")
            try blocked.end()
        }
        let session = try MenuSession(checkout, fault: "voice")
        try session.control(cloud)
        try session.send(line)
        try session.expect("speaking")
        let first = try session.received(line)
        #expect(first.helper == "ElevenLabsSpeaker")
        // Private controls never enter the speaker's input queue. Only a fresh
        // stop for the same playback may interrupt, even before a new request.
        try session.awaitArm()
        try session.send("fixture-wrong", "fixture-old", line)
        _ = try session.received(line)
        try session.send("fixture-stop")
        try session.expect("quiet")
        try session.expect("muted")
        try session.send("fixture-zero", line, request, line)
        try session.expect("listening")
        let next = try session.received(request)
        try session.expect("speaking")
        _ = try session.received(line)
        #expect(next.pid != first.pid)
        // The same stop arriving again cannot mute the replacement. An ordinary
        // request invalidates the current token before a delayed signal arrives.
        try session.awaitArm()
        try session.send("fixture-wrong", request, "fixture-zero", "fixture-stop", line)
        try session.expect("quiet")
        _ = try session.received(request)
        try session.expect("speaking")
        _ = try session.received(line)
        let off = cloud.replacingOccurrences(of: "\"voice_barge_in\":true", with: "\"voice_barge_in\":false")
        try session.awaitArm()
        try session.control(off)
        try session.send("fixture-zero", "fixture-stop", request)
        try session.expect("quiet")
        _ = try session.received(request)
        try session.control(cloud)
        try session.send("fixture-unavailable")
        try session.expect("voice_unavailable")
        try session.send(line, request)
        try session.expect("speaking")
        try session.expect("quiet")
        _ = try session.received(line)
        _ = try session.received(request)
        try session.end()
    }
}
