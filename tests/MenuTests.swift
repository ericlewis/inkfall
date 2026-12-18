import Foundation

final class UserDefaults {
    static let standard = UserDefaults()
    var values: [String: Any] = [:]
    func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    func object(forKey key: String) -> Any? { values[key] }
    func string(forKey key: String) -> String? { values[key] as? String }
    func set(_ value: Any, forKey key: String) { values[key] = value }
}

struct LocalVoice {
    static func installed() -> [LocalVoice] {
        precondition(!Thread.isMainThread)
        return [LocalVoice()]
    }
}

@MainActor final class SkydiveMonitor {
    static var publish: (([Int32]) -> Void)?
    init(onChange: @escaping ([Int32]) -> Void) {
        Self.publish = onChange
        onChange([51])
    }
}

@main @MainActor
struct MenuTests {
    static func until(_ condition: () -> Bool, line: Int = #line) async {
        for _ in 0..<300 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        fatalError("Timeout at line \(line)")
    }

    static func exerciseModel() async {
        let model = MenuModel()
        let show = SkydiveMonitor.publish!
        await until { model.voices.count == 1 }
        precondition(!model.active && !model.autoConnect && model.bargeIn && !model.cloud)
        model.connect(pid: 999)
        show([51, 52])
        model.autoConnect = true
        precondition(!model.active)
        show([51])
        precondition(model.active && !model.ready)
        await until { model.ready }
        model.localVoice = "Amélie (French (Canada))"
        model.bargeIn = false
        model.useElevenLabs(voice: "bad/id", key: "test-only")
        precondition(!model.cloud && model.error != nil)
        model.useElevenLabs(voice: "example-id", key: "test-only", name: "Cedar")
        precondition(model.cloud && model.error == nil && model.selectedVoice == "Cedar")
        model.useElevenLabs(voice: "replacement", key: "", name: "Fern")
        precondition(model.selectedVoice == "Fern" && model.selection.voice == "replacement")
        let defaults = UserDefaults.standard.values
        precondition(Set(defaults.keys) == ["autoConnect", "localVoice", "bargeIn"])
        precondition(model.localEngines.map(\.id) == ["voca"])
        model.useModel(.voca, model: "micro", voice: "sm3", speed: 1.2)
        precondition(!model.cloud && model.selectedEngine == "Micro Voca")
        precondition(model.selectedVoice == "Story · Male")
        // Simulate installing a voice-only adapter with no model or barge-in.
        let dir = AdapterCatalog.root.appendingPathComponent("radio")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = dir.appendingPathComponent("speak")
        try! Data("#!/bin/sh\nexit 1\n".utf8).write(to: script)
        try! FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let json = #"""
        {"version":1,"id":"radio","name":"Radio","voices":[{"id":"one","name":"Studio"}],
         "options":[{"id":"room","name":"Room","choices":[{"id":"large","name":"Large"},{"id":"small","name":"Small"}]}]}
        """#
        try! Data(json.utf8).write(to: dir.appendingPathComponent("adapter.json"))
        model.refreshAdapters()
        let dropIn = model.localEngines.first { $0.id == "radio" }!
        model.useModel(dropIn, model: nil, voice: "one")
        precondition(model.selectedEngine == "Radio" && model.selectedVoice == "Studio")
        precondition(!model.selection.engine.supportsBargeIn && model.selection.settings["room"] == "large")
        model.setOption("room", value: "small")
        precondition(model.selection.settings["room"] == "small")
        model.useLocal()
        try! FileManager.default.removeItem(at: dir)
        model.refreshAdapters()
        precondition(model.localEngines.map(\.id) == ["voca"])
        model.stopSpeaking()
        await until { model.muted }
        model.disconnect()
        model.connect(pid: 51)
        await until { !model.active }
        show([51, 52])
        show([51])
        precondition(!model.active)
        model.connect(pid: 51)
        await until { model.ready }
        show([52])
        await until { model.ready }
        show([53])
        await until { !model.active && model.error != nil }
        show([53, 54])
        show([53])
        precondition(!model.active)
        show([54])
        await until { model.ready }
        model.bargeIn = true  // The service has closed stdin.
        await until { !model.active }
        let log = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/events")
        let events = try! String(contentsOf: log, encoding: .utf8)
        precondition(events.hasSuffix("[54,\"finished\"]\n"))
        // A clean exit can beat the workspace removal notification.
        precondition(model.error == nil)
        show([])
        precondition(model.error == nil)
        model.bargeIn = false
        model.useModel(.voca, model: "micro", voice: "sm3", speed: 1.2)
        model.useElevenLabs(voice: "example-id", key: "test-only")
        let next = MenuModel()
        precondition(!next.cloud && next.localVoice == model.localVoice && !next.bargeIn)
        precondition(next.selection.engine == .voca && next.selection.model == "micro")
        precondition(next.selection.voice == "sm3" && next.selection.speed == 1.2)
        precondition(next.autoConnect && next.active)
        await until { next.ready }
        next.autoConnect = false
        SkydiveMonitor.publish?([])
        await until { !next.active }
    }

    static func main() async throws {
        switch CommandLine.arguments.dropFirst().first {
        case "--unsafe-live": try fakeService()
        case "--exercise-menu":
            alarm(15)
            await exerciseModel()
        default:
            try runBundle()
            print("Menu lifecycle tests passed")
        }
    }

    // Run the real model inside a disposable app, with this same test binary
    // standing in for the service. No workspace, saved preferences or speakers.
    private static func runBundle() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let contents = root.appendingPathComponent("Test Menu.app/Contents")
        let binary = contents.appendingPathComponent("MacOS/TestMenu")
        let service = contents.appendingPathComponent("Helpers/inkfall")
        try files.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: service.deletingLastPathComponent(), withIntermediateDirectories: true)
        let voca = contents.appendingPathComponent("Helpers/voca/speak")
        try files.createDirectory(at: voca.deletingLastPathComponent(), withIntermediateDirectories: true)
        for destination in [binary, service, voca] {
            try files.copyItem(at: Bundle.main.executableURL!, to: destination)
        }
        let info = ["CFBundleExecutable": "TestMenu", "CFBundleIdentifier": "test.inkfall.menu"]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        let process = Process()
        process.executableURL = binary
        process.arguments = ["--exercise-menu"]
        process.environment = ["ELEVENLABS_API_KEY": "unused",
                               "INKFALL_ADAPTER_DIR": root.appendingPathComponent("Adapters").path]
        try process.run()
        process.waitUntilExit()
        precondition(process.terminationStatus == 0)

        let log = try Data(contentsOf: contents.appendingPathComponent("Helpers/events"))
        let events = try log.split(separator: 10).map { try JSONSerialization.jsonObject(with: $0) as! [Any] }
        let lifecycle = events.filter { $0[1] is String }
        let expected = [51, 51, 52, 53, 54, 51].flatMap { pid in
            ["started", "finished"].map { [pid, $0] as [Any] }
        }
        precondition(NSArray(array: lifecycle).isEqual(to: expected))
        let initial: [String: Any] = ["type": "configure", "tts": "say", "voice": "", "barge_in": true]
        var local = initial
        local["voice"] = "Amélie (French (Canada))"
        var uninterrupted = local
        uninterrupted["barge_in"] = false
        var cloud = uninterrupted
        cloud["voice"] = "example-id"
        cloud["tts"] = "elevenlabs"
        var replacement = cloud
        replacement["voice"] = "replacement"
        var vocaCommand = uninterrupted
        vocaCommand["tts"] = "voca"
        vocaCommand["model"] = "micro"
        vocaCommand["voice"] = "sm3"
        vocaCommand["speed"] = 1.2
        var radio = uninterrupted
        radio["tts"] = "radio"
        radio["voice"] = "one"
        radio["settings"] = ["room": "large"]
        var smallRoom = radio
        smallRoom["settings"] = ["room": "small"]
        let commands = [initial, local, uninterrupted, cloud, replacement, vocaCommand, radio, smallRoom, uninterrupted,
                        ["type": "stop_speaking"]]
        precondition(NSArray(array: events[1...commands.count].map { $0[1] }).isEqual(to: commands))
        precondition(NSArray(array: events[events.count - 2]).isEqual(to: [51, vocaCommand]))
    }

    private static func fakeService() throws {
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
}
