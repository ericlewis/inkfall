import Foundation
import Observation

#if SWIFT_PACKAGE
    import InkfallCore
#endif

@Observable
@MainActor
final class MenuModel {
    struct VoiceGroup: Identifiable {
        let language: String
        let voices: [LocalVoice]
        var id: String { language }
    }

    private(set) var macVoices: [LocalVoice] = []
    private(set) var macVoiceGroups: [VoiceGroup] = []
    private(set) var pids: [Int32] = []
    private(set) var error: String?
    private var phase = Phase.idle
    private(set) var selection: SpeechSelection
    private let defaults: UserDefaults
    private let helpersDirectory: URL
    private let adaptersDirectory: URL?
    private let loadKey: () async throws -> String
    private let requestAlertPermission: @MainActor () async -> Bool
    private let postAlert: @MainActor (String) -> Void
    private var apiKey: String?
    private var elevenLabsVoiceName: String?
    private(set) var additionalEngines: [SpeechEngine]
    private(set) var mode = "complete"
    private(set) var fallbackVoice: String?
    private(set) var usingFallback = false
    let preview: ElevenLabsPreview
    private(set) var speaking = false {
        didSet { preview.setReplyPlaying(speaking) }
    }
    private(set) var alertsEnabled: Bool
    private(set) var requestingAlerts = false
    private let bundledEngines: [SpeechEngine]
    var autoConnect: Bool {
        didSet {
            defaults.set(autoConnect, forKey: "autoConnect")
            connectAutomatically()
        }
    }
    var bargeIn: Bool {
        didSet {
            defaults.set(bargeIn, forKey: "bargeIn")
            if !bargeIn && voiceBargeIn { voiceBargeIn = false } else { configure() }
        }
    }
    // Experimental and intentionally scoped to this launch.
    var voiceBargeIn = false { didSet { configure() } }
    private(set) var voiceBargeInAvailable = true
    var canUseVoiceBargeIn: Bool {
        bargeIn && voiceBargeInAvailable && (usingFallback || selection.engine.directory == nil)
    }
    var voiceBargeInDetail: String {
        if !bargeIn { return "Turn on Barge-in first" }
        if !voiceBargeInAvailable { return "Unavailable · Request stops only" }
        if !canUseVoiceBargeIn { return "Requires a built-in voice" }
        return "Verified headphones only"
    }
    var macVoice: String {
        didSet {
            defaults.set(macVoice, forKey: "localVoice")
            useMacVoice()
        }
    }

    private enum Phase { case idle, loadingKey, connecting, listening, muted, disconnecting }
    @ObservationIgnored private var monitor: AnyObject?
    @ObservationIgnored private var service: MenuService?
    @ObservationIgnored private var pendingKey: (pid: Int32, task: Task<Void, Never>)?
    @ObservationIgnored private var needsSelection = false
    @ObservationIgnored private var attempted = Set<Int32>()

    var active: Bool { phase != .idle }
    var ready: Bool { phase == .listening || phase == .muted }
    var muted: Bool { phase == .muted }
    var usingElevenLabs: Bool { selection.engine.requiresKey }
    var hasActiveKey: Bool { apiKey != nil }
    var selectedEngine: String {
        let engine = selection.engine
        if engine == .say { return "On this Mac" }
        return engine.models.first { $0.id == selection.model }?.name ?? engine.name
    }
    var selectedVoice: String {
        if usingElevenLabs, let elevenLabsVoiceName { return elevenLabsVoiceName }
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

    init(
        preview: ElevenLabsPreview? = nil,
        defaults: UserDefaults = .standard,
        helpersDirectory: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers"),
        adaptersDirectory: URL? = nil,
        loadLocalVoices: @escaping @Sendable () -> [LocalVoice] = { LocalVoice.installed() },
        requestAlertPermission: @escaping @MainActor () async -> Bool = { await MenuAlerts.shared.requestPermission() },
        postAlert: @escaping @MainActor (String) -> Void = { MenuAlerts.shared.post($0) },
        observeSkydive: @MainActor (@escaping @MainActor ([Int32]) -> Void) -> AnyObject? = {
            SkydiveMonitor(onChange: $0)
        },
        loadKey: (() async throws -> String)? = nil
    ) {
        self.preview = preview ?? ElevenLabsPreview()
        self.defaults = defaults
        self.helpersDirectory = helpersDirectory
        self.adaptersDirectory = adaptersDirectory
        self.requestAlertPermission = requestAlertPermission
        self.postAlert = postAlert
        self.loadKey = loadKey ?? { try await ElevenLabsKeychain.shared.load() }
        autoConnect = defaults.bool(forKey: "autoConnect")
        bargeIn = defaults.object(forKey: "bargeIn") as? Bool ?? true
        alertsEnabled = defaults.bool(forKey: "errorNotifications")
        if let name = defaults.string(forKey: "fallbackVoice") {
            fallbackVoice = SpeechEngine.say.select(voice: name)?.voice
        }
        bundledEngines = SpeechEngine.builtIns.filter { !$0.models.isEmpty && $0.available(in: helpersDirectory) }
        let discovered = adaptersDirectory.map { AdapterCatalog.discover(in: $0) } ?? AdapterCatalog.discover()
        additionalEngines = bundledEngines + discovered
        let voice = defaults.string(forKey: "localVoice") ?? ""
        macVoice = voice
        // Older builds remembered only the last Voca model and macOS voice.
        let saved =
            defaults.object(forKey: "lastSelection") as? [String: Any]
            ?? defaults.object(forKey: "localModel") as? [String: Any]
        selection = Self.macVoiceSelection(voice)
        if let saved, let id = saved["engine"] as? String {
            let engines = [SpeechEngine.say, .elevenLabs] + additionalEngines
            if let engine = engines.first(where: { $0.id == id }),
                engine.revision == saved["revision"] as? String,
                let voiceID = saved["voice"] as? String,
                let choice = engine.select(
                    model: saved["model"] as? String, voice: voiceID,
                    speed: saved["speed"] as? Double,
                    settings: saved["settings"] as? [String: String] ?? [:])
            {
                selection = choice
                if engine.requiresKey { elevenLabsVoiceName = saved["name"] as? String }
                if engine.supportsChunks && saved["mode"] as? String == "stream" { mode = "stream" }
            } else {
                needsSelection = true
                if fallbackVoice == nil {
                    report("The previous player changed or is unavailable. Choose a voice or connect with macOS.")
                }
            }
        }
        monitor = observeSkydive { [weak self] pids in
            guard let self else { return }
            self.pids = pids
            // A manual stop or failed attach lasts until that instance goes away.
            self.attempted.formIntersection(pids)
            if let pid = self.service?.pid ?? self.pendingKey?.pid, !pids.contains(pid) { self.disconnect() }
            self.connectAutomatically()
        }
        Task { [weak self] in
            let voices = await Task.detached(priority: .utility) { loadLocalVoices() }.value
            guard let self else { return }
            let grouped = Dictionary(grouping: voices) { voice in
                let language = String(voice.locale.prefix { $0 != "_" && $0 != "-" })
                return Locale.current.localizedString(forLanguageCode: language)?.capitalized ?? language
            }
            self.macVoices = voices
            self.macVoiceGroups = grouped.keys.sorted().map {
                VoiceGroup(language: $0, voices: grouped[$0] ?? [])
            }
        }
    }

    private static func macVoiceSelection(_ name: String) -> SpeechSelection {
        SpeechEngine.say.select(voice: name) ?? .systemVoice
    }

    func setAlertsEnabled(_ enabled: Bool) async {
        guard !requestingAlerts else { return }
        requestingAlerts = true
        defer { requestingAlerts = false }
        alertsEnabled = enabled ? await requestAlertPermission() : false
        defaults.set(alertsEnabled, forKey: "errorNotifications")
        if enabled && !alertsEnabled {
            error = "Allow Inkfall alerts in System Settings → Notifications."
        }
    }

    private func report(_ message: String) {
        error = message
        if alertsEnabled { postAlert(message) }
    }

    // nil disables fallback. An empty name means the macOS system voice.
    func setFallback(_ voice: String?) {
        if let voice {
            guard SpeechEngine.say.select(voice: voice) != nil else { return }
            defaults.set(voice, forKey: "fallbackVoice")
        } else {
            defaults.removeObject(forKey: "fallbackVoice")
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
        if alertsEnabled { postAlert("The preferred player is unavailable. Using the macOS fallback voice.") }
    }

    func refreshAdapters() {
        let discovered = adaptersDirectory.map { AdapterCatalog.discover(in: $0) } ?? AdapterCatalog.discover()
        let engines = bundledEngines + discovered
        if engines != additionalEngines { additionalEngines = engines }
        if selection.engine.directory != nil && !engines.contains(selection.engine) {
            needsSelection = true
            selection = Self.macVoiceSelection(macVoice)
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
            pids.count == 1, !attempted.contains(pids[0])
        else { return }
        connect(pid: pids[0])
    }

    func connect(pid: Int32) {
        guard !active, pids.contains(pid) else { return }
        if needsSelection {
            if fallbackVoice != nil { activateFallback() } else { rememberSelection() }
        }
        attempted.insert(pid)
        error = nil
        // Never open capture with a temporary local voice while Keychain is
        // unlocking. A newer selection or a disconnect wins over a late read.
        if usingElevenLabs && apiKey == nil {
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
        voiceBargeInAvailable = true
        phase = .connecting
        service = MenuService(
            pid: pid,
            executableURL: helpersDirectory.appendingPathComponent("inkfall")
        ) { [weak self] state in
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
        service?.close()
    }

    private func receive(_ state: String?) {
        // Skydive can exit before the workspace delivers its removal.
        guard let state, state != "closed" else {
            speaking = false
            if state == nil && phase != .disconnecting {
                report("The Skydive connection ended unexpectedly.")
            }
            service = nil
            phase = .idle
            usingFallback = false
            connectAutomatically()
            return
        }
        guard phase != .disconnecting else { return }
        switch state {
        case "voice_unavailable":
            voiceBargeInAvailable = false
            if voiceBargeIn { voiceBargeIn = false }
        case "speaking": speaking = true
        case "quiet": speaking = false
        case "listening": phase = .listening
        case "muted":
            speaking = false
            phase = .muted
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
        service?.send(["type": "stop_speaking"])
    }

    private func effectiveKey(_ entered: String) -> String {
        let value = entered.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty && usingElevenLabs ? apiKey ?? "" : value
    }

    func fetchVoices(key: String) async throws -> [ElevenLabsVoice] {
        try await ElevenLabsVoices.fetch(key: effectiveKey(key))
    }

    func useElevenLabs(voice: String, key: String, name: String? = nil) {
        let voice = voice.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = effectiveKey(key)
        guard let choice = SpeechEngine.elevenLabs.select(voice: voice),
            !key.isEmpty, key.utf8.count <= 4096, key.rangeOfCharacter(from: .controlCharacters) == nil
        else {
            error = "Enter a valid ElevenLabs voice ID and API key."
            return
        }
        error = nil
        if selection.engine != choice.engine { mode = "complete" }
        elevenLabsVoiceName = name
        selection = choice
        apiKey = key
        selectionChanged()
    }

    func forgetElevenLabsKey(remove: @MainActor () async throws -> Void) async throws {
        try await remove()
        // Dismissing the picker can cancel its task during deletion. Once the
        // key is gone, stop using it in the active service and saved selection.
        if usingElevenLabs { useMacVoice() }
    }

    func useMacVoice() {
        let choice = Self.macVoiceSelection(macVoice)
        error = nil
        if selection.engine != choice.engine { mode = "complete" }
        selection = choice
        apiKey = nil
        elevenLabsVoiceName = nil
        selectionChanged()
    }

    func useEngine(
        _ engine: SpeechEngine, model: String? = nil, voice: String? = nil, speed: Double? = nil,
        settings: [String: String]? = nil
    ) {
        let same = selection.engine == engine
        let values = settings ?? (same ? selection.settings : [:])
        guard additionalEngines.contains(engine),
            let choice = engine.select(model: model, voice: voice, speed: speed, settings: values)
        else {
            error = "This model, voice or option is unavailable."
            return
        }
        error = nil
        apiKey = nil
        elevenLabsVoiceName = nil
        if !same { mode = "complete" }
        selection = choice
        selectionChanged()
    }

    func setOption(_ id: String, value: String) {
        var values = selection.settings
        values[id] = value
        useEngine(
            selection.engine, model: selection.model, voice: selection.voice,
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
        if usingElevenLabs && key != apiKey {
            if pendingKey != nil { disconnect() }
            defaults.removeObject(forKey: "lastSelection")
            // A restored voice without its original key would otherwise
            // read the replacement from Keychain on the next connection.
            if apiKey == nil {
                selection = Self.macVoiceSelection(macVoice)
                elevenLabsVoiceName = nil
            }
        }
    }

    private func rememberSelection() {
        var saved: [String: Any] = [
            "engine": selection.engine.id, "voice": selection.voice,
            "settings": selection.settings, "mode": mode,
        ]
        saved["model"] = selection.model
        saved["speed"] = selection.speed
        saved["name"] = elevenLabsVoiceName
        saved["revision"] = selection.engine.revision
        defaults.set(saved, forKey: "lastSelection")
        defaults.removeObject(forKey: "localModel")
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
        guard let service, phase != .disconnecting else { return }
        var message: [String: Any] = ["type": "configure", "barge_in": bargeIn]
        if voiceBargeIn && canUseVoiceBargeIn { message["voice_barge_in"] = true }
        if usingFallback, let fallbackVoice {
            message["tts"] = "say"
            message["voice"] = fallbackVoice
            service.send(message)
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
        service.send(message)
    }
}

private final class MenuService {
    let pid: Int32
    private let input = Pipe()
    private let writes = DispatchQueue(label: "inkfall.service.commands")

    init(pid: Int32, executableURL: URL, report: @escaping @MainActor (String?) -> Void) {
        self.pid = pid
        writes.async { [input] in
            let process = Process()
            let output = Pipe()
            process.executableURL = executableURL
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
                (try? process.run()) != nil
            else {
                try? input.fileHandleForWriting.close()
                DispatchQueue.main.async { MainActor.assumeIsolated { report(nil) } }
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
                        DispatchQueue.main.async { MainActor.assumeIsolated { report(state) } }
                        pending.removeSubrange(...end)
                    }
                    guard pending.count <= 1024 else {
                        DispatchQueue.main.async { MainActor.assumeIsolated { report("error") } }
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
