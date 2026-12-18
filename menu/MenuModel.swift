import Combine
import Foundation

@MainActor
final class MenuModel: ObservableObject {
    @Published private(set) var voices: [LocalVoice] = []
    @Published private(set) var pids: [Int32] = []
    @Published private(set) var error: String?
    @Published private var phase = Phase.idle
    @Published private(set) var selection: SpeechSelection
    private let loadKey: () async throws -> String
    private var apiKey: String?
    private var cloudVoiceName: String?
    @Published private(set) var localEngines: [SpeechEngine]
    @Published private(set) var mode = "complete"
    @Published private(set) var fallbackVoice: String?
    @Published private(set) var usingFallback = false
    let preview: ElevenLabsPreview
    @Published private(set) var speaking = false {
        didSet { preview.setReplyPlaying(speaking) }
    }
    @Published private(set) var alertsEnabled: Bool
    @Published private(set) var requestingAlerts = false
    private let bundledModels: [SpeechEngine]
    @Published var autoConnect: Bool {
        didSet {
            UserDefaults.standard.set(autoConnect, forKey: "autoConnect")
            connectAutomatically()
        }
    }
    @Published var bargeIn: Bool {
        didSet {
            UserDefaults.standard.set(bargeIn, forKey: "bargeIn")
            if !bargeIn && voiceBargeIn { voiceBargeIn = false }
            else { configure() }
        }
    }
    // Experimental and intentionally scoped to this launch.
    @Published var voiceBargeIn = false { didSet { configure() } }
    @Published private(set) var voiceAvailable = true
    var canUseVoiceBargeIn: Bool {
        bargeIn && voiceAvailable && (usingFallback || selection.engine.directory == nil)
    }
    var voiceDetail: String {
        if !bargeIn { return "Turn on Barge-in first" }
        if !voiceAvailable { return "Unavailable · Request stops only" }
        if !canUseVoiceBargeIn { return "Requires a built-in voice" }
        return "Stop when Skydive hears you"
    }
    @Published var localVoice: String {
        didSet {
            UserDefaults.standard.set(localVoice, forKey: "localVoice")
            useLocal()
        }
    }

    private enum Phase { case idle, loadingKey, connecting, listening, muted, disconnecting }
    private var monitor: SkydiveMonitor?
    private var session: MenuService?
    private var pendingKey: (pid: Int32, task: Task<Void, Never>)?
    private var needsSelection = false
    private var attempted = Set<Int32>()

    var active: Bool { phase != .idle }
    var ready: Bool { phase == .listening || phase == .muted }
    var muted: Bool { phase == .muted }
    var cloud: Bool { selection.engine.requiresKey }
    var hasActiveKey: Bool { apiKey != nil }
    var selectedEngine: String {
        let engine = selection.engine
        if engine == .say { return "On this Mac" }
        return engine.models.first { $0.id == selection.model }?.name ?? engine.name
    }
    var selectedVoice: String {
        if cloud, let cloudVoiceName { return cloudVoiceName }
        if selection.voice.isEmpty { return selection.engine == .say ? "System Default" : selection.engine.name }
        return selection.engine.voices.first { $0.id == selection.voice }?.name ?? selection.voice
    }
    var status: String {
        switch phase {
        case .idle:
            if pids.isEmpty { return autoConnect ? "Waiting for Skydive" : "Skydive is closed" }
            return pids.count > 1 ? "Choose a Skydive session" : "Disconnected"
        case .loadingKey: return "Loading saved key…"
        case .connecting: return "Connecting…"
        case .listening: return usingFallback ? "Using fallback voice" : "Listening"
        case .muted: return "Muted until the next request"
        case .disconnecting: return "Disconnecting…"
        }
    }

    init(preview: ElevenLabsPreview? = nil, loadKey: (() async throws -> String)? = nil) {
        self.preview = preview ?? ElevenLabsPreview()
        self.loadKey = loadKey ?? { try await ElevenLabsKeychain.shared.load() }
        let defaults = UserDefaults.standard
        autoConnect = defaults.bool(forKey: "autoConnect")
        bargeIn = defaults.object(forKey: "bargeIn") as? Bool ?? true
        alertsEnabled = defaults.bool(forKey: "errorNotifications")
        if let name = defaults.string(forKey: "fallbackVoice") {
            fallbackVoice = SpeechEngine.say.select(voice: name)?.voice
        }
        let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers")
        bundledModels = SpeechEngine.builtIns.filter { !$0.models.isEmpty && $0.available(in: helpers) }
        localEngines = bundledModels + AdapterCatalog.discover()
        let voice = defaults.string(forKey: "localVoice") ?? ""
        localVoice = voice
        // Older builds remembered only the last Voca model and macOS voice.
        let saved = defaults.object(forKey: "lastSelection") as? [String: Any]
            ?? defaults.object(forKey: "localModel") as? [String: Any]
        selection = Self.macVoice(voice)
        if let saved, let id = saved["engine"] as? String {
            let engines = [SpeechEngine.say, .elevenLabs] + localEngines
            if let engine = engines.first(where: { $0.id == id }),
               engine.revision == saved["revision"] as? String,
               let voiceID = saved["voice"] as? String,
               let choice = engine.select(model: saved["model"] as? String, voice: voiceID,
                                          speed: saved["speed"] as? Double,
                                          settings: saved["settings"] as? [String: String] ?? [:]) {
                selection = choice
                if engine.requiresKey { cloudVoiceName = saved["name"] as? String }
                if engine.supportsChunks && saved["mode"] as? String == "stream" { mode = "stream" }
            } else {
                needsSelection = true
                if fallbackVoice == nil {
                    report("The previous player changed or is unavailable. Choose a voice or connect with macOS.")
                }
            }
        }
        monitor = SkydiveMonitor { [weak self] pids in
            guard let self else { return }
            self.pids = pids
            // A manual stop or failed attach lasts until that instance goes away.
            self.attempted.formIntersection(pids)
            if let pid = self.session?.pid ?? self.pendingKey?.pid, !pids.contains(pid) { self.disconnect() }
            self.connectAutomatically()
        }
        Task { [weak self] in
            let voices = await Task.detached(priority: .utility) { LocalVoice.installed() }.value
            self?.voices = voices
        }
    }

    private static func macVoice(_ name: String) -> SpeechSelection {
        SpeechEngine.say.select(voice: name)
            ?? SpeechSelection(engine: .say, model: nil, voice: "", speed: nil)
    }

    func setAlertsEnabled(_ enabled: Bool) async {
        guard !requestingAlerts else { return }
        requestingAlerts = true
        defer { requestingAlerts = false }
        alertsEnabled = enabled ? await MenuAlerts.shared.requestPermission() : false
        UserDefaults.standard.set(alertsEnabled, forKey: "errorNotifications")
        if enabled && !alertsEnabled {
            error = "Allow Inkfall alerts in System Settings → Notifications."
        }
    }

    private func report(_ message: String) {
        error = message
        if alertsEnabled { MenuAlerts.shared.post(message) }
    }

    // nil disables fallback. An empty name means the macOS system voice.
    func setFallback(_ voice: String?) {
        if let voice {
            guard SpeechEngine.say.select(voice: voice) != nil else { return }
            UserDefaults.standard.set(voice, forKey: "fallbackVoice")
        } else {
            UserDefaults.standard.removeObject(forKey: "fallbackVoice")
        }
        fallbackVoice = voice
        if usingFallback && voice == nil {
            disconnect()
        } else {
            configure()
            connectAutomatically()
        }
    }

    private func activateFallback() {
        usingFallback = true
        error = nil
        if alertsEnabled { MenuAlerts.shared.post("The preferred player is unavailable. Using the macOS fallback voice.") }
    }

    func refreshAdapters() {
        let engines = bundledModels + AdapterCatalog.discover()
        if engines != localEngines { localEngines = engines }
        if selection.engine.directory != nil && !engines.contains(selection.engine) {
            needsSelection = true
            selection = Self.macVoice(localVoice)
            mode = "complete"
            if fallbackVoice != nil && active {
                activateFallback()
                configure()
            } else {
                disconnect()
                report("The selected adapter changed or was removed. Select a voice again.")
            }
        }
    }

    private func connectAutomatically() {
        guard autoConnect, !needsSelection || fallbackVoice != nil,
              pids.count == 1, !attempted.contains(pids[0]) else { return }
        connect(pid: pids[0])
    }

    func connect(pid: Int32) {
        guard !active, pids.contains(pid) else { return }
        if needsSelection {
            if fallbackVoice != nil { activateFallback() }
            else { rememberSelection() }
        }
        attempted.insert(pid)
        error = nil
        // Never open capture with a temporary local voice while Keychain is
        // unlocking. A newer selection or a disconnect wins over a late read.
        if cloud && apiKey == nil {
            phase = .loadingKey
            let task = Task { [weak self, loadKey] in
                do {
                    let key = try await loadKey()
                    guard let self, !Task.isCancelled else { return }
                    self.pendingKey = nil
                    self.apiKey = key
                    self.startService(pid: pid)
                } catch {
                    guard let self, !Task.isCancelled else { return }
                    self.pendingKey = nil
                    if self.fallbackVoice != nil {
                        self.activateFallback()
                        self.startService(pid: pid)
                    } else {
                        self.phase = .idle
                        self.report("Couldn’t load the ElevenLabs key. Enter it under Voice or choose another player.")
                    }
                }
            }
            pendingKey = (pid, task)
            return
        }
        startService(pid: pid)
    }

    private func startService(pid: Int32) {
        voiceAvailable = true
        phase = .connecting
        session = MenuService(pid: pid) { [weak self] state in
            self?.receive(state)
        }
        configure()
    }

    func disconnect() {
        guard active, phase != .disconnecting else { return }
        speaking = false
        if let pendingKey {
            pendingKey.task.cancel()
            self.pendingKey = nil
            phase = .idle
            return
        }
        phase = .disconnecting
        session?.close()
    }

    private func receive(_ state: String?) {
        // Skydive can exit before the workspace delivers its removal.
        guard let state, state != "closed" else {
            speaking = false
            if state == nil && phase != .disconnecting {
                report("The Skydive connection ended unexpectedly.")
            }
            session = nil
            phase = .idle
            usingFallback = false
            connectAutomatically()
            return
        }
        guard phase != .disconnecting else { return }
        switch state {
        case "voice_unavailable":
            voiceAvailable = false
            if voiceBargeIn { voiceBargeIn = false }
        case "speaking": speaking = true
        case "quiet": speaking = false
        case "listening": phase = .listening
        case "muted": speaking = false; phase = .muted
        case "fallback" where fallbackVoice != nil && !usingFallback:
            activateFallback()
            phase = .listening
            configure()
        case "player_error":
            report("Speech stopped. Check your voice settings and reconnect.")
            disconnect()
        default:
            report("Inkfall couldn’t continue. Check Skydive and the selected voice.")
            disconnect()
        }
    }

    func stopSpeaking() {
        if preview.activeID != nil {
            preview.stop()
            return
        }
        guard phase == .listening else { return }
        session?.send(["type": "stop_speaking"])
    }

    private func effectiveKey(_ entered: String) -> String {
        let value = entered.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty && cloud ? apiKey ?? "" : value
    }

    func fetchVoices(key: String) async throws -> [ElevenLabsVoice] {
        try await ElevenLabsVoices.fetch(key: effectiveKey(key))
    }

    func useElevenLabs(voice: String, key: String, name: String? = nil) {
        let voice = voice.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = effectiveKey(key)
        guard let choice = SpeechEngine.elevenLabs.select(voice: voice),
              !key.isEmpty, key.utf8.count <= 4096, key.rangeOfCharacter(from: .controlCharacters) == nil else {
            error = "Enter a valid ElevenLabs voice ID and API key."
            return
        }
        error = nil
        if selection.engine != choice.engine { mode = "complete" }
        cloudVoiceName = name
        selection = choice
        apiKey = key
        selectionChanged()
    }

    func useLocal() {
        let choice = Self.macVoice(localVoice)
        error = nil
        if selection.engine != choice.engine { mode = "complete" }
        selection = choice
        apiKey = nil
        cloudVoiceName = nil
        selectionChanged()
    }

    func useModel(_ engine: SpeechEngine, model: String?, voice: String, speed: Double? = nil,
                  settings: [String: String]? = nil) {
        let same = selection.engine == engine
        let values = settings ?? (same ? selection.settings : [:])
        guard localEngines.contains(engine),
              let choice = engine.select(model: model, voice: voice, speed: speed, settings: values) else {
            error = "This model, voice or option is unavailable."
            return
        }
        error = nil
        apiKey = nil
        cloudVoiceName = nil
        if !same { mode = "complete" }
        selection = choice
        selectionChanged()
    }

    func setOption(_ id: String, value: String) {
        var values = selection.settings
        values[id] = value
        useModel(selection.engine, model: selection.model, voice: selection.voice,
                 speed: selection.speed, settings: values)
    }

    func setStreaming(_ enabled: Bool) {
        guard selection.engine.supportsChunks else { return }
        mode = enabled ? "stream" : "complete"
        selectionChanged()
    }

    // Only an applied voice is a playback preference. In particular, browsing
    // a different ElevenLabs account must not pair its key with an older ID.
    func didSaveKey(_ key: String) {
        if cloud && key != apiKey {
            if pendingKey != nil { disconnect() }
            UserDefaults.standard.removeObject(forKey: "lastSelection")
            // A restored voice without its original key would otherwise
            // read the replacement from Keychain on the next connection.
            if apiKey == nil {
                selection = Self.macVoice(localVoice)
                cloudVoiceName = nil
            }
        }
    }

    private func rememberSelection() {
        var saved: [String: Any] = ["engine": selection.engine.id, "voice": selection.voice,
                                    "settings": selection.settings, "mode": mode]
        saved["model"] = selection.model
        saved["speed"] = selection.speed
        saved["name"] = cloudVoiceName
        saved["revision"] = selection.engine.revision
        UserDefaults.standard.set(saved, forKey: "lastSelection")
        UserDefaults.standard.removeObject(forKey: "localModel")
        needsSelection = false
    }

    private func selectionChanged() {
        usingFallback = false
        rememberSelection()
        if let pendingKey {
            pendingKey.task.cancel()
            self.pendingKey = nil
            startService(pid: pendingKey.pid)
        } else {
            configure()
        }
    }

    private func configure() {
        guard let session, phase != .disconnecting else { return }
        var message: [String: Any] = ["type": "configure", "barge_in": bargeIn]
        if voiceBargeIn && canUseVoiceBargeIn { message["voice_barge_in"] = true }
        if usingFallback, let fallbackVoice {
            message["tts"] = "say"
            message["voice"] = fallbackVoice
            session.send(message)
            return
        }
        message["tts"] = selection.engine.id
        message["voice"] = selection.voice
        message["model"] = selection.model
        message["revision"] = selection.engine.revision
        message["speed"] = selection.speed
        if !selection.settings.isEmpty { message["settings"] = selection.settings }
        if mode != "complete" { message["mode"] = mode }
        message["api_key"] = apiKey
        message["fallback_voice"] = fallbackVoice
        session.send(message)
    }
}

private final class MenuService {
    let pid: Int32
    private let input = Pipe()
    private let writes = DispatchQueue(label: "inkfall.service.commands")

    init(pid: Int32, report: @escaping @MainActor (String?) -> Void) {
        self.pid = pid
        writes.async { [input] in
            let process = Process()
            let output = Pipe()
            process.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/inkfall")
            process.arguments = ["--unsafe-live", "--service", "--pid", String(pid)]
            process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("ELEVENLABS_") }
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            // EOF and child exit can arrive in either order. Register before
            // launch, then deliver the exit after draining the last status.
            let exited = DispatchGroup()
            exited.enter()
            process.terminationHandler = { _ in exited.leave() }
            let fd = input.fileHandleForWriting.fileDescriptor
            guard fcntl(fd, F_SETNOSIGPIPE, 1) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
                  (try? process.run()) != nil else {
                try? input.fileHandleForWriting.close()
                DispatchQueue.main.async { report(nil) }
                return
            }

            // A session owns the connection until the service exits, even after stdin EOF.
            DispatchQueue.global().async {
                let reader = output.fileHandleForReading
                var pending = Data()
                while true {
                    let chunk = reader.availableData
                    if chunk.isEmpty { break }
                    pending.append(chunk)
                    while let end = pending.firstIndex(of: 10) {
                        let message = try? JSONSerialization.jsonObject(with: pending[..<end]) as? [String: String]
                        let state = message?["state"] ?? "error"
                        DispatchQueue.main.async { report(state) }
                        pending.removeSubrange(...end)
                    }
                    guard pending.count <= 1024 else {
                        DispatchQueue.main.async { report("error") }
                        break
                    }
                }
                try? reader.close()
                exited.notify(queue: .main) {
                    let success = process.terminationReason == .exit && process.terminationStatus == 0
                    MainActor.assumeIsolated { report(success ? "closed" : nil) }
                }
            }
        }
    }

    func send(_ command: [String: Any]) {
        guard let json = try? JSONSerialization.data(withJSONObject: command) else { return }
        writes.async { [input] in
            let writer = input.fileHandleForWriting
            do {
                try writer.write(contentsOf: json + [10])
            } catch {
                try? writer.close()
            }
        }
    }

    func close() {
        writes.async { [input] in try? input.fileHandleForWriting.close() }
    }

    deinit { close() }
}
