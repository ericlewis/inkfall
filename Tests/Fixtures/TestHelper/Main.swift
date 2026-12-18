import Foundation
import InkfallCore

private struct Call: Codable {
    let helper: String
    let pid: Int32
    let args: [String]
    let body: String
}

private let launcherHelpers: Set<String> = ["InkfallCapture", "SaySpeaker", "ElevenLabsSpeaker", "voca/speak"]
private let demo = #"{"type":"assistant_response","id":"test","text":"Hello"}"# + "\n"
private let request = #"{"type":"request_started","id":"q1","source":"typed"}"#

// Plays the part of /usr/bin/say for SayTests without touching an audio device.
private func runFakeSay() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    precondition(args.count == 4 && args[0] == "-v" && args.suffix(2) == ["-f", "-"])
    let path = args[1]
    if path.hasSuffix("/closed") {
        close(STDIN_FILENO)
        return
    }
    signal(SIGTERM, SIG_IGN)
    let text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    if text == "failure" { exit(17) }
    let log = FileHandle(forWritingAtPath: path)!
    log.seekToEndOfFile()
    log.write(try JSONEncoder().encode(text) + Data([10]))
    log.closeFile()
    if text == "old" {
        // A stubborn process forces the adapter to use its bounded kill path.
        for _ in 0..<500 {
            if FileManager.default.fileExists(atPath: path + ".release") { return }
            usleep(10_000)
        }
        exit(18)
    }
}

// Child process modes for WatchdogTests.
private func runWatchdogChild(_ mode: String) -> Never {
    // Reset inherited signal dispositions/masks from test runners (e.g. swift-testing).
    var empty: sigset_t = 0
    sigemptyset(&empty)
    sigprocmask(SIG_SETMASK, &empty, nil)
    signal(SIGTERM, SIG_DFL)
    signal(SIGUSR1, SIG_DFL)
    signal(SIGALRM, SIG_DFL)
    alarm(8)
    var mask: sigset_t = 0
    if mode == "ignore" { signal(SIGTERM, SIG_IGN) }
    if mode == "recover" {
        sigaddset(&mask, SIGTERM)
        sigprocmask(SIG_BLOCK, &mask, nil)
    }
    guard write(STDOUT_FILENO, "R", 1) == 1 else { exit(2) }
    if mode == "recover" {
        var received: Int32 = 0
        guard sigwait(&mask, &received) == 0, received == SIGTERM,
            write(STDOUT_FILENO, "T", 1) == 1
        else { exit(2) }
        // Keep draining for longer than the one-second escalation grace.
        sleep(1)
        usleep(500_000)
        exit(0)
    }
    while true { pause() }
}

// Fake menu service process for MenuTests.
private func runFakeMenuService() throws {
    let args = CommandLine.arguments
    precondition(args.count == 5 && Array(args[1...3]) == ["--unsafe-live", "--service", "--pid"])
    precondition(ProcessInfo.processInfo.environment["ELEVENLABS_API_KEY"] == nil)
    let pid = Int(args[4])!
    let url = URL(fileURLWithPath: args[0]).deletingLastPathComponent().appendingPathComponent("events")
    let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
    precondition(fd >= 0)
    let log = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    func record(_ event: Any) throws {
        try log.write(contentsOf: JSONSerialization.data(withJSONObject: [pid, event]) + [10])
    }
    try record("started")
    let output = FileHandle.standardOutput
    while let line = readLine() {
        var command = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
        if command["tts"] as? String == "elevenlabs" {
            let key = command.removeValue(forKey: "api_key")
            precondition(key as? String == "test-only")
        }
        try record(command)
        if pid == 57 && command["voice_barge_in"] as? Bool == true {
            try output.write(contentsOf: Data("{\"state\":\"voice_unavailable\"}\n".utf8))
            continue
        }
        if pid == 56 {
            let state = command["barge_in"] as? Bool == false ? "speaking" : "quiet"
            try output.write(contentsOf: Data("{\"state\":\"listening\"}\n{\"state\":\"\(state)\"}\n".utf8))
            continue
        }
        if pid == 55 && command["tts"] as? String == "elevenlabs" {
            try output.write(contentsOf: Data("{\"state\":\"fallback\"}\n".utf8))
            continue
        }
        if pid == 53 {
            try output.write(contentsOf: Data("{\"state\":\"error\"}\n".utf8))
            continue
        }
        if pid == 54 {
            try FileHandle.standardInput.close()
            try output.write(contentsOf: Data("{\"state\":\"listening\"}\n".utf8))
            // EOF can arrive before the helper finishes disconnecting.
            try output.close()
            usleep(250_000)
            break
        }
        let state = command["type"] as? String == "stop_speaking" ? "muted" : "listening"
        try output.write(contentsOf: Data("{\"state\":".utf8))
        usleep(10_000)
        try output.write(contentsOf: Data("\"\(state)\"}\n".utf8))
    }
    usleep(80_000)
    try record("finished")
}

// Fake helper process for LauncherTests.
private func runLauncherFixture(_ helper: String) throws {
    let env = ProcessInfo.processInfo.environment
    let root = URL(fileURLWithPath: env["TEST_DIRECTORY"]!)
    let args = Array(CommandLine.arguments.dropFirst())
    let service = env["TEST_SERVICE"] != nil
    let fault = env["TEST_FAULT"]
    let cloud = helper == "ElevenLabsSpeaker" && !args.contains("--dry-run")
    precondition(env["ELEVENLABS_API_KEY"] == (cloud ? "private-key" : nil))
    func record(_ name: String, _ body: String = "") throws {
        let call = Call(helper: helper, pid: getpid(), args: args, body: body)
        let fd = open(root.appendingPathComponent(name).path, O_WRONLY | O_APPEND, 0o600)
        precondition(fd >= 0)
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: JSONEncoder().encode(call) + Data([10]))
        try file.close()
    }

    if helper == "InkfallCapture" {
        try record("calls")
        if service {
            precondition(args == ["--unsafe-live", "--pid", "42", "--voice-control"])
            if fault == "capture" { exit(19) }
            let control = dup(STDIN_FILENO)
            defer { close(control) }
            var token: UInt64 = 0
            let fd = open(root.appendingPathComponent("events").path, O_RDONLY)
            precondition(fd >= 0 && dup2(fd, STDIN_FILENO) == STDIN_FILENO)
            close(fd)
            if fault != "late-ready" { fputs("listening to Skydive PID 42\n", stderr) }
            while let line = readLine() {
                if fault?.hasPrefix("voice") == true, line.hasPrefix("fixture-") {
                    if line == "fixture-request-only" {
                        var fd = pollfd(fd: control, events: Int16(POLLIN), revents: 0)
                        let idle = poll(&fd, 1, 400) == 0
                        try record("spoken", idle ? "request-only" : "unexpected voice token")
                        continue
                    }
                    if line == "fixture-unavailable" {
                        fputs("inkfall: voice unavailable\n", stderr)
                        continue
                    }
                    if line == "fixture-read" || line == "fixture-zero" {
                        var fd = pollfd(fd: control, events: Int16(POLLIN), revents: 0)
                        var word: UInt64 = 0
                        precondition(poll(&fd, 1, 3000) == 1 && read(control, &word, 8) == 8)
                        precondition((word == 0) == (line == "fixture-zero"))
                        if word != 0 {
                            token = word
                            try record("spoken", "armed")
                        }
                        continue
                    }
                    let now = DispatchTime.now().uptimeNanoseconds
                    let time = line == "fixture-old" ? now - 1_000_000_000 : now
                    let id = line == "fixture-wrong" ? token &+ 1 : token
                    let stop = #"{"type":"voice_stop","playback":\#(id),"time":\#(time)}"#
                    try FileHandle.standardOutput.write(contentsOf: Data((stop + "\n").utf8))
                } else if fault == "late-ready" && line == "ready" {
                    fputs("listening to Skydive PID 42\n", stderr)
                } else {
                    try FileHandle.standardOutput.write(contentsOf: Data((line + "\n").utf8))
                }
            }
        } else {
            try FileHandle.standardOutput.write(contentsOf: Data(demo.utf8))
            if env["TEST_IDLE"] != nil { sleep(8) }
        }
        exit(Int32(env["TEST_CAPTURE_STATUS"] ?? "0")!)
    }
    if service {
        try record("calls")
        if cloud && fault == "pipe" {
            close(STDIN_FILENO)
            try record("spoken", "closed")
            sleep(8)  // The service must detect a broken pipe before child exit.
            exit(8)
        }
        while let line = readLine() {
            if fault?.hasPrefix("voice") == true {
                precondition(env["INKFALL_PLAYBACK_GATE"] == nil)
                PlaybackSignal.set(line != request)
            } else if fault == "playback" {
                precondition(env["INKFALL_PLAYBACK_EVENTS"] == "1")
                try FileHandle.standardOutput.write(contentsOf: Data("ignore\nspeaking\nquiet\n".utf8))
            } else if fault == "late-ready" {
                let signal = line == request ? "quiet\n" : "speaking\n"
                // Fill more than one pipe buffer with ignorable lines. The first
                // signal must drain before we acknowledge it to the test driver.
                let padding = String(repeating: String(repeating: "x", count: 240) + "\n", count: 1024)
                try FileHandle.standardOutput.write(contentsOf: Data((signal + padding).utf8))
            }
            try record("spoken", line)
            if cloud && fault == "cloud" { exit(0) }
            if fault == "both" { exit(9) }
        }
    } else if env["TEST_IDLE"] != nil {
        precondition(readLine() == String(demo.dropLast()))
        exit(7)
    } else {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        try record("calls", String(decoding: data, as: UTF8.self))
    }
    exit(Int32(env["TEST_SPEAKER_STATUS"] ?? "0")!)
}

@main
enum TestHelper {
    static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        let executable = URL(fileURLWithPath: CommandLine.arguments[0])
        let kind = executable.lastPathComponent == "speak" ? "voca/speak" : executable.lastPathComponent
        if launcherHelpers.contains(kind) {
            return try runLauncherFixture(kind)
        }
        if args.first == "-v" {
            return try runFakeSay()
        }
        if let first = args.first, ["idle", "ignore", "recover"].contains(first) {
            runWatchdogChild(first)
        }
        if args.first == "--unsafe-live" {
            return try runFakeMenuService()
        }
        fputs("TestHelper: unknown invocation\n", stderr)
        exit(2)
    }
}
