import AppKit
import Foundation
import InkfallCore
import SwiftUI
import TestSupport
import Testing

@testable import InkfallMenuKit

@MainActor
private final class MenuHarness {
    let root: URL
    let helpers: URL
    let adapters: URL
    let log: URL
    let suiteName: String
    let defaults: UserDefaults
    var allowAlerts = false
    var alertRequests = 0
    var alertMessages: [String] = []
    var publish: (@MainActor ([Int32]) -> Void)?

    init() throws {
        let files = FileManager.default
        root = files.temporaryDirectory.appendingPathComponent("InkfallMenuTests-\(UUID().uuidString)")
        helpers = root.appendingPathComponent("Helpers")
        adapters = root.appendingPathComponent("Adapters")
        log = helpers.appendingPathComponent("events")
        suiteName = "inkfall.menu.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)

        try files.createDirectory(at: helpers, withIntermediateDirectories: true)
        try files.createDirectory(at: adapters, withIntermediateDirectories: true)
        let helper = TestProducts.executable("TestHelper")
        let service = helpers.appendingPathComponent("inkfall")
        let voca = helpers.appendingPathComponent("voca/speak")
        try files.createDirectory(at: voca.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: helper, to: service)
        try files.copyItem(at: helper, to: voca)
    }

    func cleanup() {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }

    func clearDefaults() {
        defaults.removePersistentDomain(forName: suiteName)
    }

    func defaultValues() -> [String: Any] {
        defaults.persistentDomain(forName: suiteName) ?? [:]
    }

    func makeModel(preview: ElevenLabsPreview? = nil, loadKey: (() async throws -> String)? = nil) -> MenuModel {
        MenuModel(
            preview: preview,
            defaults: defaults,
            helpersDirectory: helpers,
            adaptersDirectory: adapters,
            loadLocalVoices: {
                precondition(!Thread.isMainThread)
                return [LocalVoice(name: "Samantha", locale: "en_US")]
            },
            requestAlertPermission: { [weak self] in
                guard let self else { return false }
                self.alertRequests += 1
                return self.allowAlerts
            },
            postAlert: { [weak self] message in
                self?.alertMessages.append(message)
            },
            observeSkydive: { [weak self] onChange in
                self?.publish = onChange
                onChange([51])
                return nil
            },
            loadKey: loadKey
        )
    }
}

@MainActor
private func until(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
    for _ in 0..<300 {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("Timed out waiting for menu state", sourceLocation: sourceLocation)
}

@Suite("Menu Layout and Lifecycle", .serialized)
struct MenuTests {
    // Measure the menu offscreen with the in-memory model fixtures.
    @Test @MainActor func voiceLayout() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let harness = try MenuHarness()
        defer { harness.cleanup() }
        let model = harness.makeModel()
        func size(_ name: String) -> CGSize {
            model.useElevenLabs(voice: "example-id", key: "test-only", name: name)
            #expect(model.selectedVoice == name)
            let view = NSHostingView(rootView: InkfallMenu(model: model))
            return view.fittingSize
        }

        let compact = size("Cedar")
        let rowan = size("Rowan — Warm, Reassuring, Calming")
        let long = size("Avery — A calm, friendly voice for science, nature, and news")
        #expect(compact.width == 354 && rowan == compact)
        #expect(long.width == compact.width && long.height > compact.height)
    }

    @Test @MainActor func voiceBargeIn() async throws {
        let harness = try MenuHarness()
        defer { harness.cleanup() }
        let model = harness.makeModel()
        #expect(!model.voiceBargeIn && model.canUseVoiceBargeIn)
        harness.publish?([57])
        model.connect(pid: 57)
        await until { model.ready }
        model.voiceBargeIn = true
        await until { !model.voiceBargeInAvailable }
        #expect(model.ready && !model.voiceBargeIn && !model.canUseVoiceBargeIn && model.bargeIn)
        model.disconnect()
        await until { !model.active }
        harness.publish?([58])
        model.connect(pid: 58)
        await until { model.ready }
        #expect(model.canUseVoiceBargeIn)
        model.voiceBargeIn = true
        model.bargeIn = false
        #expect(!model.voiceBargeIn && !model.canUseVoiceBargeIn)
        model.bargeIn = true
        #expect(!model.voiceBargeIn && model.canUseVoiceBargeIn)
        model.voiceBargeIn = true
        model.disconnect()
        await until { !model.active }
        #expect(!harness.makeModel().voiceBargeIn)
        let text = try String(contentsOf: harness.log, encoding: .utf8)
        #expect(text.contains("voice_barge_in") && !text.contains("mic_barge_in"))
    }

    @Test @MainActor func previewCoordination() async throws {
        let harness = try MenuHarness()
        defer { harness.cleanup() }
        var played = 0
        var stopped = 0
        let sample = ElevenLabsPreview(
            fetch: { _ in Data([1]) },
            play: { _, _ in
                played += 1
                return { stopped += 1 }
            })
        let model = harness.makeModel(preview: sample)
        let voice = ElevenLabsVoice(
            id: "test", name: "Example", category: nil, labels: [:],
            previewURL: URL(string: "https://example.invalid/sample"))
        let choice = model.selection
        sample.toggle(voice)
        await until { played == 1 }
        model.stopSpeaking()
        #expect(stopped == 1 && !model.muted && model.selection == choice)
        harness.publish?([56])
        model.connect(pid: 56)
        await until { model.ready }
        sample.toggle(voice)
        await until { played == 2 }
        model.stopSpeaking()
        #expect(stopped == 2 && !model.muted)
        sample.toggle(voice)
        await until { played == 3 }
        model.bargeIn = false
        await until { model.speaking }
        #expect(stopped == 3 && sample.state == .idle)
        sample.toggle(voice)
        #expect(sample.state == .idle)
        model.bargeIn = true
        await until { !model.speaking }
        sample.toggle(voice)
        await until { played == 4 }
        model.stopSpeaking()
        model.disconnect()
        await until { !model.active }
        #expect(model.selection == choice && stopped == 4)
        let text = try String(contentsOf: harness.log, encoding: .utf8)
        #expect(!text.contains("stop_speaking") && !text.contains("elevenlabs"))
    }

    @Test @MainActor func forgetKeySurvivesPickerCancellation() async throws {
        let harness = try MenuHarness()
        defer { harness.cleanup() }
        let model = harness.makeModel()
        model.useElevenLabs(voice: "example-id", key: "test-only")
        model.connect(pid: 51)
        await until { model.ready }

        do {
            try await model.forgetElevenLabsKey { throw CocoaError(.userCancelled) }
            Issue.record("A failed removal must surface its error")
        } catch {
            #expect(model.usingElevenLabs && model.hasActiveKey)
        }

        let removal = Task { @MainActor in
            try await model.forgetElevenLabsKey {
                // Simulate the picker closing while Keychain completes deletion.
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        try await removal.value
        #expect(removal.isCancelled)
        #expect(!model.hasActiveKey && model.selection.engine == .say)
        #expect(harness.makeModel().selection.engine == .say)
        model.disconnect()
        await until { !model.active }
        let events = try String(contentsOf: harness.log, encoding: .utf8)
        #expect(events.contains("\"tts\":\"say\""))
        #expect(!events.contains("test-only"))
    }

    @Test @MainActor func restoration() async throws {
        let harness = try MenuHarness()
        defer { harness.cleanup() }
        harness.defaults.set(["engine": "voca", "model": "micro", "voice": "sm3", "speed": 1.2], forKey: "localModel")
        let local = harness.makeModel()
        #expect(local.selection.engine == .voca && local.selection.voice == "sm3")
        #expect(local.selection.model == "micro" && local.selection.speed == 1.2)
        local.macVoice = "Samantha"
        local.setStreaming(true)
        let say = harness.makeModel()
        #expect(say.selection.engine == .say && say.selectedVoice == "Samantha" && say.mode == "stream")
        say.useEngine(.voca, model: "tiny", voice: "am6", speed: 1.1)
        let voca = harness.makeModel()
        #expect(voca.selection == say.selection && voca.mode == "complete")

        let dir = harness.adapters.appendingPathComponent("demo")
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
        let demo = try #require(voca.additionalEngines.first { $0.id == "demo" })
        #expect(demo.available(in: harness.helpers))
        voca.useEngine(demo)
        #expect(voca.selectedVoice == "First")
        #expect(voca.selection.arguments == ["--voice", "one", "--option", "tone=warm"])
        voca.useEngine(demo, voice: "two", speed: 1.2)
        voca.setOption("tone", value: "soft")
        voca.setStreaming(true)
        let restored = harness.makeModel()
        #expect(restored.selection == voca.selection && restored.mode == "stream")
        #expect(restored.selectedVoice == "Second" && restored.selection.settings["tone"] == "soft")
        harness.defaults.set(true, forKey: "autoConnect")
        try Data("#!/bin/sh\nexit 42\n".utf8).write(to: file)
        let replaced = harness.makeModel()
        #expect(!replaced.active && replaced.error != nil && replaced.selection.engine == .say)
        try FileManager.default.removeItem(at: dir)
        let missing = harness.makeModel()
        #expect(!missing.active && missing.error != nil)

        harness.defaults.set(false, forKey: "autoConnect")
        missing.useElevenLabs(voice: "named-id", key: "test-only", name: "Fern")
        let offline = harness.makeModel { fatalError("read Keychain without a connection") }
        #expect(offline.usingElevenLabs && offline.selectedVoice == "Fern" && !offline.active)
        harness.defaults.set(true, forKey: "autoConnect")
        let denied = harness.makeModel { throw CocoaError(.userCancelled) }
        await until { !denied.active }
        #expect(denied.usingElevenLabs && denied.error != nil && !denied.hasActiveKey)
        var resume: CheckedContinuation<String, Never>?
        let delayed = harness.makeModel { await withCheckedContinuation { resume = $0 } }
        await until { resume != nil }
        delayed.disconnect()
        resume?.resume(returning: "test-only")
        await Task.yield()
        #expect(!delayed.active && !delayed.hasActiveKey)
        resume = nil
        let changedMidLoad = harness.makeModel { await withCheckedContinuation { resume = $0 } }
        await until { resume != nil }
        changedMidLoad.useMacVoice()
        resume?.resume(returning: "discard-this-key")
        await until { changedMidLoad.ready }
        #expect(!changedMidLoad.usingElevenLabs && !changedMidLoad.hasActiveKey)
        changedMidLoad.disconnect()
        await until { !changedMidLoad.active }
        let text = try String(contentsOf: harness.log, encoding: .utf8)
        #expect(text.contains("\"tts\":\"say\"") && !text.contains("elevenlabs"))
        try FileManager.default.removeItem(at: harness.log)
        harness.defaults.set(false, forKey: "autoConnect")
        missing.useElevenLabs(voice: "named-id", key: "test-only")
        missing.didSaveKey("test-only")
        #expect(harness.makeModel().usingElevenLabs)
        missing.didSaveKey("different-account")
        let changed = harness.makeModel()
        #expect(!changed.usingElevenLabs)
        changed.useElevenLabs(voice: "manual-id", key: "test-only")
        let manual = harness.makeModel { fatalError("loaded a replacement key for the previous voice") }
        #expect(manual.usingElevenLabs && manual.selectedVoice == "manual-id")
        // Browse with a replacement key, cancel the picker, then connect
        // without quitting the app or applying a new ElevenLabs voice.
        manual.didSaveKey("different-account")
        #expect(!manual.usingElevenLabs && !manual.hasActiveKey)
        manual.connect(pid: 51)
        await until { manual.ready }
        manual.disconnect()
        await until { !manual.active }
        let afterCancel = try String(contentsOf: harness.log, encoding: .utf8)
        #expect(afterCancel.contains("\"tts\":\"say\"") && !afterCancel.contains("elevenlabs"))
        try FileManager.default.removeItem(at: harness.log)
        #expect(!harness.makeModel().usingElevenLabs)
        manual.useElevenLabs(voice: "manual-id", key: "test-only")
        manual.useMacVoice()
        #expect(harness.makeModel().selection.engine == .say)
    }

    @Test @MainActor func fallback() async throws {
        let harness = try MenuHarness()
        defer { harness.cleanup() }
        #expect(harness.alertRequests == 0 && harness.alertMessages.isEmpty)
        let model = harness.makeModel()
        #expect(model.fallbackVoice == nil && !model.alertsEnabled)
        await model.setAlertsEnabled(true)
        #expect(!model.alertsEnabled && model.error != nil)
        harness.allowAlerts = true
        await model.setAlertsEnabled(true)
        #expect(model.alertsEnabled && harness.alertRequests == 2)
        model.setFallback("Samantha")
        model.useElevenLabs(voice: "private-id", key: "test-only", name: "Private Voice")
        harness.defaults.set(true, forKey: "autoConnect")
        let denied = harness.makeModel { throw CocoaError(.userCancelled) }
        await until { denied.ready }
        #expect(denied.usingElevenLabs && denied.usingFallback && denied.fallbackVoice == "Samantha")
        #expect(harness.alertMessages.count == 1)
        denied.disconnect()
        await until { !denied.active }
        let recovered = harness.makeModel { "test-only" }
        await until { recovered.ready }
        #expect(recovered.usingElevenLabs && !recovered.usingFallback && recovered.selectedVoice == "Private Voice")
        recovered.autoConnect = false
        recovered.disconnect()
        await until { !recovered.active }

        // The service reports a speaker failure while capture stays alive.
        harness.publish?([55])
        recovered.connect(pid: 55)
        await until { recovered.ready && recovered.usingFallback }
        #expect(harness.alertMessages.count == 2)
        recovered.setFallback("")
        recovered.bargeIn = false
        recovered.disconnect()
        await until { !recovered.active }
        #expect(
            harness.alertMessages.allSatisfy {
                !$0.contains("private-id") && !$0.contains("test-only") && !$0.contains("Private Voice")
                    && !$0.contains("Samantha")
            })
        let restored = harness.makeModel()
        #expect(restored.usingElevenLabs && restored.fallbackVoice == "" && restored.alertsEnabled)
        await restored.setAlertsEnabled(false)
        restored.setFallback(nil)
        #expect(harness.makeModel().fallbackVoice == nil)

        let data = try Data(contentsOf: harness.log)
        let rows = try data.split(separator: 10).map { try JSONSerialization.jsonObject(with: $0) as! [Any] }
        let commands = rows.compactMap { $0[1] as? [String: Any] }
        #expect(
            commands.compactMap { $0["tts"] as? String } == ["say", "elevenlabs", "elevenlabs", "say", "say", "say"])
        #expect(commands[0]["voice"] as? String == "Samantha")
        #expect(commands[1]["fallback_voice"] as? String == "Samantha")
        #expect(commands[3]["fallback_voice"] == nil && commands[3]["api_key"] == nil)
        #expect(commands[5]["voice"] as? String == "" && commands[5]["barge_in"] as? Bool == false)
    }

    @Test @MainActor func modelLifecycle() async throws {
        let harness = try MenuHarness()
        defer { harness.cleanup() }
        let model = harness.makeModel()
        let show = try #require(harness.publish)
        await until { model.macVoices.count == 1 }
        #expect(!model.active && !model.autoConnect && model.bargeIn && !model.usingElevenLabs)
        model.connect(pid: 999)
        show([51, 52])
        model.autoConnect = true
        #expect(!model.active)
        show([51])
        #expect(model.active && !model.ready)
        await until { model.ready }
        model.macVoice = "Amélie (French (Canada))"
        model.bargeIn = false
        model.useElevenLabs(voice: "bad/id", key: "test-only")
        #expect(!model.usingElevenLabs && model.error != nil)
        model.useElevenLabs(voice: "example-id", key: "test-only", name: "Cedar")
        #expect(model.usingElevenLabs && model.error == nil && model.selectedVoice == "Cedar")
        model.useElevenLabs(voice: "replacement", key: "", name: "Fern")
        #expect(model.selectedVoice == "Fern" && model.selection.voice == "replacement")
        let defaults = harness.defaultValues()
        #expect(Set(defaults.keys) == ["autoConnect", "localVoice", "bargeIn", "lastSelection"])
        #expect(!String(describing: defaults).contains("test-only"))
        #expect(model.additionalEngines.map(\.id) == ["voca"])
        model.useEngine(.voca, model: "micro", voice: "sm3", speed: 1.2)
        #expect(!model.usingElevenLabs && model.selectedEngine == "Micro Voca")
        #expect(model.selectedVoice == "Story · Male")
        // Simulate installing a voice-only adapter with no model or barge-in.
        let dir = harness.adapters.appendingPathComponent("radio")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = dir.appendingPathComponent("speak")
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let json = #"""
            {"version":1,"id":"radio","name":"Radio","voices":[{"id":"one","name":"Studio"}],
             "options":[{"id":"room","name":"Room","choices":[{"id":"large","name":"Large"},{"id":"small","name":"Small"}]}]}
            """#
        try Data(json.utf8).write(to: dir.appendingPathComponent("adapter.json"))
        model.refreshAdapters()
        let dropIn = try #require(model.additionalEngines.first { $0.id == "radio" })
        model.useEngine(dropIn, model: nil, voice: "one")
        #expect(model.selectedEngine == "Radio" && model.selectedVoice == "Studio")
        #expect(!model.selection.engine.supportsBargeIn && model.selection.settings["room"] == "large")
        model.setOption("room", value: "small")
        #expect(model.selection.settings["room"] == "small")
        model.useMacVoice()
        try FileManager.default.removeItem(at: dir)
        model.refreshAdapters()
        #expect(model.additionalEngines.map(\.id) == ["voca"])
        model.stopSpeaking()
        await until { model.muted }
        model.disconnect()
        model.connect(pid: 51)
        await until { !model.active }
        show([51, 52])
        show([51])
        #expect(!model.active)
        model.connect(pid: 51)
        await until { model.ready }
        show([52])
        await until { model.ready }
        show([53])
        await until { !model.active && model.error != nil }
        show([53, 54])
        show([53])
        #expect(!model.active)
        show([54])
        await until { model.ready }
        model.bargeIn = true  // The service has closed stdin.
        await until { !model.active }
        let text = try String(contentsOf: harness.log, encoding: .utf8)
        #expect(text.hasSuffix("[54,\"finished\"]\n"))
        // A clean exit can beat the workspace removal notification.
        #expect(model.error == nil)
        show([])
        #expect(model.error == nil)
        model.bargeIn = false
        model.useEngine(.voca, model: "micro", voice: "sm3", speed: 1.2)
        model.useElevenLabs(voice: "example-id", key: "test-only", name: "Cedar")
        var keyReads = 0
        let next = harness.makeModel {
            keyReads += 1
            return "test-only"
        }
        #expect(next.usingElevenLabs && next.selectedVoice == "Cedar" && next.selection.voice == "example-id")
        #expect(next.macVoice == model.macVoice && !next.bargeIn)
        #expect(next.autoConnect && next.active)
        await until { next.ready }
        #expect(keyReads == 1 && next.hasActiveKey)
        next.autoConnect = false
        harness.publish?([])
        await until { !next.active }

        let log = try Data(contentsOf: harness.log)
        let events = try log.split(separator: 10).map { try JSONSerialization.jsonObject(with: $0) as! [Any] }
        let lifecycle = events.filter { $0[1] is String }
        let expected = [51, 51, 52, 53, 54, 51].flatMap { pid in
            ["started", "finished"].map { [pid, $0] as [Any] }
        }
        #expect(NSArray(array: lifecycle).isEqual(to: expected))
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
        let revision = try #require((events[7][1] as? [String: Any])?["revision"] as? String)
        #expect(revision.count == 64)
        radio["revision"] = revision
        radio["voice"] = "one"
        radio["settings"] = ["room": "large"]
        var smallRoom = radio
        smallRoom["settings"] = ["room": "small"]
        let commands = [
            initial, local, uninterrupted, cloud, replacement, vocaCommand, radio, smallRoom, uninterrupted,
            ["type": "stop_speaking"],
        ]
        #expect(NSArray(array: events[1...commands.count].map { $0[1] }).isEqual(to: commands))
        // Only one configuration is sent on relaunch, after the key is ready.
        #expect(NSArray(array: events.suffix(3)).isEqual(to: [[51, "started"], [51, cloud], [51, "finished"]]))
    }
}
