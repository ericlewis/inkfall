import Foundation
import SwiftUI

final class UserDefaults {
    static let standard = UserDefaults()
    var values: [String: Any] = [:]
    func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    func object(forKey key: String) -> Any? { values[key] }
    func string(forKey key: String) -> String? { values[key] as? String }
    func set(_ value: Any, forKey key: String) { values[key] = value }
    func removeObject(forKey key: String) { values.removeValue(forKey: key) }
}

struct LocalVoice: Identifiable {
    let name = "Samantha"
    let locale = "en_US"
    var id: String { name }

    static func installed() -> [LocalVoice] {
        precondition(!Thread.isMainThread)
        return [LocalVoice()]
    }
}

@MainActor final class MenuAlerts {
    static let shared = MenuAlerts()
    var allow = false
    var requests = 0
    var messages: [String] = []

    func requestPermission() async -> Bool { requests += 1; return allow }
    func post(_ message: String) { messages.append(message) }
}

@MainActor final class SkydiveMonitor {
    static var publish: (([Int32]) -> Void)?
    init(onChange: @escaping ([Int32]) -> Void) {
        Self.publish = onChange
        onChange([51])
    }
}

@MainActor final class SkydiveCompanion: ObservableObject {
    @Published var enabled = true
}

@main @MainActor
struct MenuTests {
    // Measure the shared controls offscreen with the in-memory model fixtures.
    static func voiceLayoutChecks() {
        defer { UserDefaults.standard.values = [:] }
        let model = MenuModel()
        let companion = SkydiveCompanion()
        func size(_ name: String) -> CGSize {
            model.useElevenLabs(voice: "example-id", key: "test-only", name: name)
            precondition(model.selectedVoice == name)
            let view = NSHostingView(rootView: InkfallMenu(model: model, companion: companion))
            return view.fittingSize
        }

        let compact = size("Cedar")
        let rowan = size("Rowan — Warm, Reassuring, Calming")
        let long = size("Avery — A calm, friendly voice for science, nature, and news")
        precondition(compact.width == 354 && rowan == compact)
        precondition(long.width == compact.width && long.height > compact.height)
    }

    static func until(_ condition: () -> Bool, line: Int = #line) async {
        for _ in 0..<300 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        fatalError("Timeout at line \(line)")
    }

    static func voiceChecks() async throws {
        let model = MenuModel()
        precondition(!model.voiceBargeIn && model.canUseVoiceBargeIn)
        SkydiveMonitor.publish?([57])
        model.connect(pid: 57)
        await until { model.ready }
        model.voiceBargeIn = true
        await until { !model.voiceAvailable }
        precondition(model.ready && !model.voiceBargeIn && !model.canUseVoiceBargeIn && model.bargeIn)
        model.disconnect()
        await until { !model.active }
        SkydiveMonitor.publish?([58])
        model.connect(pid: 58)
        await until { model.ready }
        precondition(model.canUseVoiceBargeIn)
        model.voiceBargeIn = true
        model.bargeIn = false
        precondition(!model.voiceBargeIn && !model.canUseVoiceBargeIn)
        model.bargeIn = true
        precondition(!model.voiceBargeIn && model.canUseVoiceBargeIn)
        model.voiceBargeIn = true
        model.disconnect()
        await until { !model.active }
        precondition(!MenuModel().voiceBargeIn)
        let log = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/events")
        let text = try String(contentsOf: log, encoding: .utf8)
        precondition(text.contains("voice_barge_in") && !text.contains("mic_barge_in"))
        try FileManager.default.removeItem(at: log)
        UserDefaults.standard.values = [:]
    }

    static func previewChecks() async throws {
        var played = 0
        var stopped = 0
        let sample = ElevenLabsPreview(fetch: { _ in Data([1]) }, play: { _, _ in
            played += 1
            return { stopped += 1 }
        })
        let model = MenuModel(preview: sample)
        let voice = ElevenLabsVoice(id: "test", name: "Example", category: nil, labels: [:],
                                    previewURL: URL(string: "https://example.invalid/sample"))
        let choice = model.selection
        sample.toggle(voice)
        await until { played == 1 }
        model.stopSpeaking()
        precondition(stopped == 1 && !model.muted && model.selection == choice)
        SkydiveMonitor.publish?([56])
        model.connect(pid: 56)
        await until { model.ready }
        sample.toggle(voice)
        await until { played == 2 }
        model.stopSpeaking()
        precondition(stopped == 2 && !model.muted)
        sample.toggle(voice)
        await until { played == 3 }
        model.bargeIn = false
        await until { model.speaking }
        precondition(stopped == 3 && sample.state == .idle)
        sample.toggle(voice)
        precondition(sample.state == .idle)
        model.bargeIn = true
        await until { !model.speaking }
        sample.toggle(voice)
        await until { played == 4 }
        model.stopSpeaking()
        model.disconnect()
        await until { !model.active }
        precondition(model.selection == choice && stopped == 4)
        let log = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/events")
        let text = try String(contentsOf: log, encoding: .utf8)
        precondition(!text.contains("stop_speaking") && !text.contains("elevenlabs"))
        try FileManager.default.removeItem(at: log)
        UserDefaults.standard.values = [:]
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
        precondition(Set(defaults.keys) == ["autoConnect", "localVoice", "bargeIn", "lastSelection"])
        precondition(!String(describing: defaults).contains("test-only"))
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
        model.useElevenLabs(voice: "example-id", key: "test-only", name: "Cedar")
        var keyReads = 0
        let next = MenuModel {
            keyReads += 1
            return "test-only"
        }
        precondition(next.cloud && next.selectedVoice == "Cedar" && next.selection.voice == "example-id")
        precondition(next.localVoice == model.localVoice && !next.bargeIn)
        precondition(next.autoConnect && next.active)
        await until { next.ready }
        precondition(keyReads == 1 && next.hasActiveKey)
        next.autoConnect = false
        SkydiveMonitor.publish?([])
        await until { !next.active }
    }

    static func restorationChecks() async throws {
        let defaults = UserDefaults.standard
        defaults.values = ["localModel": ["engine": "voca", "model": "micro", "voice": "sm3", "speed": 1.2]]
        let local = MenuModel()
        precondition(local.selection.engine == .voca && local.selection.voice == "sm3")
        precondition(local.selection.model == "micro" && local.selection.speed == 1.2)
        local.localVoice = "Samantha"
        local.setStreaming(true)
        let say = MenuModel()
        precondition(say.selection.engine == .say && say.selectedVoice == "Samantha" && say.mode == "stream")
        say.useModel(.voca, model: "tiny", voice: "am6", speed: 1.1)
        let voca = MenuModel()
        precondition(voca.selection == say.selection && voca.mode == "complete")

        let dir = AdapterCatalog.root.appendingPathComponent("demo")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("speak")
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        let manifest = #"""
        {"version":1,"id":"demo","name":"Demo","features":["stream"],
         "voices":[{"id":"one","name":"First"},{"id":"two","name":"Second"}],
         "speed":{"min":0.8,"max":1.4},"options":[{"id":"tone","name":"Tone",
         "choices":[{"id":"warm","name":"Warm"},{"id":"soft","name":"Soft"}]}]}
        """#
        try Data(manifest.utf8).write(to: dir.appendingPathComponent("adapter.json"))
        voca.refreshAdapters()
        voca.useModel(voca.localEngines.first { $0.id == "demo" }!, model: nil, voice: "two", speed: 1.2)
        voca.setOption("tone", value: "soft")
        voca.setStreaming(true)
        let restored = MenuModel()
        precondition(restored.selection == voca.selection && restored.mode == "stream")
        precondition(restored.selectedVoice == "Second" && restored.selection.settings["tone"] == "soft")
        defaults.set(true, forKey: "autoConnect")
        try Data("#!/bin/sh\nexit 42\n".utf8).write(to: file)
        let replaced = MenuModel()
        precondition(!replaced.active && replaced.error != nil && replaced.selection.engine == .say)
        try FileManager.default.removeItem(at: dir)
        let missing = MenuModel()
        precondition(!missing.active && missing.error != nil)

        defaults.set(false, forKey: "autoConnect")
        missing.useElevenLabs(voice: "named-id", key: "test-only", name: "Fern")
        let offline = MenuModel { fatalError("read Keychain without a connection") }
        precondition(offline.cloud && offline.selectedVoice == "Fern" && !offline.active)
        defaults.set(true, forKey: "autoConnect")
        let denied = MenuModel { throw CocoaError(.userCancelled) }
        await until { !denied.active }
        precondition(denied.cloud && denied.error != nil && !denied.hasActiveKey)
        var resume: CheckedContinuation<String, Never>?
        let delayed = MenuModel { await withCheckedContinuation { resume = $0 } }
        await until { resume != nil }
        delayed.disconnect()
        resume?.resume(returning: "test-only")
        await Task.yield()
        precondition(!delayed.active && !delayed.hasActiveKey)
        resume = nil
        let changedMidLoad = MenuModel { await withCheckedContinuation { resume = $0 } }
        await until { resume != nil }
        changedMidLoad.useLocal()
        resume?.resume(returning: "discard-this-key")
        await until { changedMidLoad.ready }
        precondition(!changedMidLoad.cloud && !changedMidLoad.hasActiveKey)
        changedMidLoad.disconnect()
        await until { !changedMidLoad.active }
        // Keep the following lifecycle test independent of this session.
        let log = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/events")
        let text = try String(contentsOf: log, encoding: .utf8)
        precondition(text.contains("\"tts\":\"say\"") && !text.contains("elevenlabs"))
        try FileManager.default.removeItem(at: log)
        defaults.set(false, forKey: "autoConnect")
        missing.useElevenLabs(voice: "named-id", key: "test-only")
        missing.didSaveKey("test-only")
        precondition(MenuModel().cloud)
        missing.didSaveKey("different-account")
        let changed = MenuModel()
        precondition(!changed.cloud)
        changed.useElevenLabs(voice: "manual-id", key: "test-only")
        let manual = MenuModel { fatalError("loaded a replacement key for the previous voice") }
        precondition(manual.cloud && manual.selectedVoice == "manual-id")
        // Browse with a replacement key, cancel the picker, then connect
        // without quitting the app or applying a new ElevenLabs voice.
        manual.didSaveKey("different-account")
        precondition(!manual.cloud && !manual.hasActiveKey)
        manual.connect(pid: 51)
        await until { manual.ready }
        manual.disconnect()
        await until { !manual.active }
        let afterCancel = try String(contentsOf: log, encoding: .utf8)
        precondition(afterCancel.contains("\"tts\":\"say\"") && !afterCancel.contains("elevenlabs"))
        try FileManager.default.removeItem(at: log)
        precondition(!MenuModel().cloud)
        manual.useElevenLabs(voice: "manual-id", key: "test-only")
        manual.useLocal()
        precondition(MenuModel().selection.engine == .say)
        defaults.values = [:]
    }

    static func fallbackChecks() async throws {
        let alerts = MenuAlerts.shared
        let defaults = UserDefaults.standard
        precondition(alerts.requests == 0 && alerts.messages.isEmpty)
        let model = MenuModel()
        precondition(model.fallbackVoice == nil && !model.alertsEnabled)
        await model.setAlertsEnabled(true)
        precondition(!model.alertsEnabled && model.error != nil)
        alerts.allow = true
        await model.setAlertsEnabled(true)
        precondition(model.alertsEnabled && alerts.requests == 2)
        model.setFallback("Samantha")
        model.useElevenLabs(voice: "private-id", key: "test-only", name: "Private Voice")
        defaults.set(true, forKey: "autoConnect")
        let denied = MenuModel { throw CocoaError(.userCancelled) }
        await until { denied.ready }
        precondition(denied.cloud && denied.usingFallback && denied.fallbackVoice == "Samantha")
        precondition(alerts.messages.count == 1)
        denied.disconnect()
        await until { !denied.active }
        let recovered = MenuModel { "test-only" }
        await until { recovered.ready }
        precondition(recovered.cloud && !recovered.usingFallback && recovered.selectedVoice == "Private Voice")
        recovered.autoConnect = false
        recovered.disconnect()
        await until { !recovered.active }

        // The service reports a renderer failure while capture stays alive.
        SkydiveMonitor.publish?([55])
        recovered.connect(pid: 55)
        await until { recovered.ready && recovered.usingFallback }
        precondition(alerts.messages.count == 2)
        recovered.setFallback("")
        recovered.bargeIn = false
        recovered.disconnect()
        await until { !recovered.active }
        precondition(alerts.messages.allSatisfy { !$0.contains("private-id") && !$0.contains("test-only") &&
            !$0.contains("Private Voice") && !$0.contains("Samantha") })
        let restored = MenuModel()
        precondition(restored.cloud && restored.fallbackVoice == "" && restored.alertsEnabled)
        await restored.setAlertsEnabled(false)
        restored.setFallback(nil)
        precondition(MenuModel().fallbackVoice == nil)

        let log = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/events")
        let data = try Data(contentsOf: log)
        let rows = try data.split(separator: 10).map { try JSONSerialization.jsonObject(with: $0) as! [Any] }
        let commands = rows.compactMap { $0[1] as? [String: Any] }
        precondition(commands.compactMap { $0["tts"] as? String } == ["say", "elevenlabs", "elevenlabs", "say", "say", "say"])
        precondition(commands[0]["voice"] as? String == "Samantha")
        precondition(commands[1]["fallback_voice"] as? String == "Samantha")
        precondition(commands[3]["fallback_voice"] == nil && commands[3]["api_key"] == nil)
        precondition(commands[5]["voice"] as? String == "" && commands[5]["barge_in"] as? Bool == false)
        try FileManager.default.removeItem(at: log)
        defaults.values = [:]
    }

    static func main() async throws {
        switch CommandLine.arguments.dropFirst().first {
        case "--unsafe-live": try fakeService()
        case "--exercise-menu":
            alarm(15)
            try await voiceChecks()
            try await previewChecks()
            try await restorationChecks()
            try await fallbackChecks()
            await exerciseModel()
        default:
            try runBundle()
            print("Menu layout and lifecycle tests passed")
        }
    }

    // Run the real model inside a disposable app, with this same test binary
    // standing in for the service. No workspace, saved preferences or speakers.
    private static func runBundle() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let adapters = root.appendingPathComponent("Adapters").path
        setenv("INKFALL_ADAPTER_DIR", adapters, 1)
        NSApplication.shared.setActivationPolicy(.prohibited)
        voiceLayoutChecks()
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
        process.environment = ["ELEVENLABS_API_KEY": "unused", "INKFALL_ADAPTER_DIR": adapters]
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
        let revision = (events[7][1] as! [String: Any])["revision"] as! String
        precondition(revision.count == 64)
        radio["revision"] = revision
        radio["voice"] = "one"
        radio["settings"] = ["room": "large"]
        var smallRoom = radio
        smallRoom["settings"] = ["room": "small"]
        let commands = [initial, local, uninterrupted, cloud, replacement, vocaCommand, radio, smallRoom, uninterrupted,
                        ["type": "stop_speaking"]]
        precondition(NSArray(array: events[1...commands.count].map { $0[1] }).isEqual(to: commands))
        // Only one configuration is sent on relaunch, after the key is ready.
        precondition(NSArray(array: events.suffix(3)).isEqual(to: [[51, "started"], [51, cloud], [51, "finished"]]))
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
}
