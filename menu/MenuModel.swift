import Combine
import Foundation

@MainActor
final class MenuModel: ObservableObject {
    @Published private(set) var voices: [LocalVoice] = []
    @Published private(set) var pids: [Int32] = []
    @Published private(set) var error: String?
    @Published private var phase = Phase.idle
    @Published private var elevenLabs: (voice: String, key: String)?
    @Published var autoConnect: Bool {
        didSet {
            UserDefaults.standard.set(autoConnect, forKey: "autoConnect")
            connectAutomatically()
        }
    }
    @Published var bargeIn: Bool {
        didSet {
            UserDefaults.standard.set(bargeIn, forKey: "bargeIn")
            configure()
        }
    }
    @Published var localVoice: String {
        didSet {
            UserDefaults.standard.set(localVoice, forKey: "localVoice")
            if !cloud { configure() }
        }
    }

    private enum Phase { case idle, connecting, listening, muted, disconnecting }
    private var monitor: SkydiveMonitor?
    private var session: MenuService?
    private var attempted = Set<Int32>()

    var active: Bool { phase != .idle }
    var ready: Bool { phase == .listening || phase == .muted }
    var muted: Bool { phase == .muted }
    var cloud: Bool { elevenLabs != nil }
    var selectedVoice: String { elevenLabs?.voice ?? (localVoice.isEmpty ? "System Default" : localVoice) }
    var status: String {
        switch phase {
        case .idle:
            if pids.isEmpty { return autoConnect ? "Waiting for Skydive" : "Skydive is closed" }
            return pids.count > 1 ? "Choose a Skydive session" : "Disconnected"
        case .connecting: return "Connecting…"
        case .listening: return "Listening"
        case .muted: return "Muted until the next request"
        case .disconnecting: return "Disconnecting…"
        }
    }

    init() {
        let defaults = UserDefaults.standard
        autoConnect = defaults.bool(forKey: "autoConnect")
        bargeIn = defaults.object(forKey: "bargeIn") as? Bool ?? true
        localVoice = defaults.string(forKey: "localVoice") ?? ""
        monitor = SkydiveMonitor { [weak self] pids in
            guard let self else { return }
            self.pids = pids
            // A manual stop or failed attach lasts until that instance goes away.
            self.attempted.formIntersection(pids)
            if let session = self.session, !pids.contains(session.pid) { self.disconnect() }
            self.connectAutomatically()
        }
        Task { [weak self] in
            let voices = await Task.detached(priority: .utility) { LocalVoice.installed() }.value
            self?.voices = voices
        }
    }

    private func connectAutomatically() {
        guard autoConnect, pids.count == 1, !attempted.contains(pids[0]) else { return }
        connect(pid: pids[0])
    }

    func connect(pid: Int32) {
        guard !active, pids.contains(pid) else { return }
        attempted.insert(pid)
        error = nil
        phase = .connecting
        session = MenuService(pid: pid) { [weak self] state in
            self?.receive(state)
        }
        configure()
    }

    func disconnect() {
        guard active, phase != .disconnecting else { return }
        phase = .disconnecting
        session?.close()
    }

    private func receive(_ state: String?) {
        // Skydive can exit before the workspace delivers its removal.
        guard let state, state != "closed" else {
            if state == nil && phase != .disconnecting {
                error = "The Skydive connection ended unexpectedly."
            }
            session = nil
            phase = .idle
            connectAutomatically()
            return
        }
        guard phase != .disconnecting else { return }
        switch state {
        case "listening": phase = .listening
        case "muted": phase = .muted
        default:
            error = "Inkfall couldn’t continue. Check Skydive and the selected voice."
            disconnect()
        }
    }

    func stopSpeaking() {
        guard phase == .listening else { return }
        session?.send(["type": "stop_speaking"])
    }

    func useElevenLabs(voice: String, key: String) {
        let voice = voice.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !voice.hasPrefix("-"),
              voice.range(of: #"^[A-Za-z0-9_-]{1,128}\z"#, options: .regularExpression) != nil,
              !key.isEmpty, key.utf8.count <= 4096, key.rangeOfCharacter(from: .controlCharacters) == nil else {
            error = "Enter a valid ElevenLabs voice ID and API key."
            return
        }
        error = nil
        elevenLabs = (voice, key)
        configure()
    }

    func useLocal() {
        error = nil
        elevenLabs = nil
        configure()
    }

    private func configure() {
        guard let session, phase != .disconnecting else { return }
        var message: [String: Any] = ["type": "configure", "barge_in": bargeIn,
                                      "tts": cloud ? "elevenlabs" : "say",
                                      "voice": elevenLabs?.voice ?? localVoice]
        if let elevenLabs { message["api_key"] = elevenLabs.key }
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
