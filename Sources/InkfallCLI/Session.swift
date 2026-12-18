import Foundation
import OSLog

#if SWIFT_PACKAGE
    import InkfallCore
#endif

// A menu session owns one capture process. Settings travel on stdin and
// acknowledgments on stdout. Only the selected renderer receives reply text.
private struct Control: Decodable {
    let type: String
    var tts: String?
    var voice: String?
    var api_key: String?
    var barge_in: Bool?
    var voice_barge_in: Bool?
    var fallback_voice: String?

    var model: String?
    var speed: Double?
    var settings: [String: String]?
    var mode: String?
    var revision: String?

    var selection: SpeechSelection? {
        guard type == "configure", let tts, let engine = SpeechEngine.engine(withID: tts),
            revision == engine.revision, let voice
        else { return nil }
        if engine.requiresKey {
            guard let api_key, !api_key.isEmpty, api_key.utf8.count <= 4096,
                api_key.rangeOfCharacter(from: .controlCharacters) == nil
            else { return nil }
        } else if api_key != nil {
            return nil
        }
        if let mode, mode != "complete" && !(mode == "stream" && engine.supportsChunks) { return nil }
        return engine.select(model: model, voice: voice, speed: speed, settings: settings ?? [:])
    }
}

// Register for exit before launching. A waitUntilExit() started from a
// different dispatch queue just after pipe EOF can miss the notification.
private struct Child {
    let process: Process
    private let exited = DispatchSemaphore(value: 0)

    init(_ process: Process, onExit: @escaping @Sendable (Process) -> Void) throws {
        self.process = process
        process.terminationHandler = { [exited] child in
            exited.signal()
            DispatchQueue.main.async { onExit(child) }
        }
        try process.run()
    }

    func stop(grace: TimeInterval, includeChildren: Bool = false) {
        guard process.isRunning else { return }
        // Only signal a group if it belongs to the speaker. Its active
        // /usr/bin/say subprocess must stop with it.
        let pid = process.processIdentifier
        let target = includeChildren && getpgid(pid) == pid ? -pid : pid
        kill(target, SIGTERM)
        if exited.wait(timeout: .now() + grace) == .timedOut, process.isRunning {
            kill(target, SIGKILL)
            _ = exited.wait(timeout: .now() + 1)
        }
    }
}

final class Session: @unchecked Sendable {
    private let tools = Tools()
    private let routeProvider: HeadphoneRouteProvider
    private var options: Options
    private var key = ""
    private var fallback: SpeechSelection?
    private var reportFallback = false
    private var bargeIn = true
    private var muted = false
    private var listening = false
    private var speaking = false
    private var voiceBargeIn = false
    private var voiceControl: FileHandle?
    private var playbackToken: UInt64 = 0
    private var outputPID: pid_t?
    private var route: PlaybackRoute?
    private let activity = Logger(subsystem: "com.ericlewis.inkfall", category: "barge-in")
    private var capture: Child?
    private var speaker: Child?
    private var input: FileHandle?
    private var stopping = false
    private var signals: [DispatchSourceSignal] = []
    private let writer = DispatchQueue(label: "inkfall.speech")
    private let slots = DispatchSemaphore(value: 128)

    init(options: Options, routeProvider: HeadphoneRouteProvider = .system) {
        self.options = options
        self.routeProvider = routeProvider
    }

    func start() throws {
        for number in [SIGINT, SIGTERM, SIGHUP] {
            signal(number, { _ in })
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { self.shutdown(0) }
            source.resume()
            signals.append(source)
        }
        if options.service {
            signal(SIGPIPE, SIG_IGN)
            readLines(.standardInput, limit: 16_384, onEnd: { self.shutdown(0) }) { data in
                try self.control(data)
            }
        } else {
            key = ProcessInfo.processInfo.environment["ELEVENLABS_API_KEY"] ?? ""
            // No relay for a CLI pipeline. The kernel connects the two helpers.
            let pipe = Pipe()
            try startSpeaker(pipe)
            do { try startCapture(pipe) } catch {
                stopSpeaker()
                throw error
            }
        }
    }

    private func startCapture(_ pipe: Pipe) throws {
        let process = tools.capture(pid: options.pid, early: options.mode == "early")
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        if options.service {
            // Only the menu service can arm a voice stop. No tokens are
            // issued to the public pipe, player processes or drop-ins.
            let control = Pipe()
            let fd = control.fileHandleForWriting.fileDescriptor
            if fcntl(fd, F_SETFL, O_NONBLOCK) == 0 {
                voiceControl = control.fileHandleForWriting
                process.arguments?.append("--voice-control")
                process.standardInput = control
            } else {
                sendStatus("voice_unavailable")
            }
            let diagnostics = Pipe()
            process.standardError = diagnostics
            readLines(diagnostics.fileHandleForReading, limit: 65536) { data in
                if !self.listening, data.starts(with: "listening to Skydive PID ".utf8) {
                    self.listening = true
                    self.status()
                    if self.speaking {
                        self.monitorPlayback(true)
                        self.sendStatus("speaking")
                    }
                } else if data.elementsEqual("inkfall: voice unavailable".utf8) {
                    self.loseVoiceControl()
                } else if self.playbackToken != 0 {
                    if data.elementsEqual("inkfall: voice baseline".utf8) { self.activity.debug("Orb baseline low") }
                    if data.elementsEqual("inkfall: voice candidate".utf8) { self.activity.debug("Orb flag rose") }
                    if data.elementsEqual("inkfall: voice ambiguous".utf8) {
                        self.activity.debug("Ambiguous orb, request stops only")
                    }
                }
            }
            readLines(pipe.fileHandleForReading, limit: 2 << 20) { try self.forward($0) }
        }
        capture = try Child(process) { child in
            self.capture = nil
            if self.options.service {
                self.shutdown(child.terminationStatus)
            } else {
                self.captureExit = child.terminationStatus
                self.finishCLI()
            }
        }
    }

    private var captureExit: Int32?
    private var speakerExit: Int32?

    private func finishCLI() {
        if let captureExit, let speakerExit { exit(speakerExit == 0 ? captureExit : speakerExit) }
    }

    private func startSpeaker(_ pipe: Pipe = Pipe()) throws {
        let process = try tools.speaker(options, key: key)
        process.standardInput = pipe
        // The service owns this channel. Third-party stdout is never treated
        // as status and CLI output (including raw PCM) stays unchanged.
        let feedback = options.service && options.selection?.engine.directory == nil ? Pipe() : nil
        if let feedback {
            process.environment?["INKFALL_PLAYBACK_EVENTS"] = "1"
            process.standardOutput = feedback
        }
        speaker = try Child(process) { child in
            guard self.speaker?.process === child else { return }
            if self.options.service {
                self.speakerFailed()
                self.status()
            } else if child.terminationStatus != 0 {
                self.shutdown(child.terminationStatus)
            } else {
                self.speaker = nil
                self.speakerExit = child.terminationStatus
                self.finishCLI()
            }
        }
        if options.service { input = pipe.fileHandleForWriting }
        if let feedback {
            readLines(feedback.fileHandleForReading, limit: 256) { [weak process] line in
                guard let process, self.speaker?.process === process else { return }
                if line.elementsEqual("speaking".utf8) {
                    self.playback(true, output: process.processIdentifier)
                } else if line.starts(with: "speaking:".utf8), self.options.selection?.engine == .say,
                    let pid = pid_t(String(decoding: line.dropFirst(9), as: UTF8.self)), pid > 1
                {
                    var info = proc_bsdinfo()
                    let size = Int32(MemoryLayout.size(ofValue: info))
                    let child =
                        proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size
                        && info.pbi_ppid == process.processIdentifier
                    self.playback(true, output: child ? pid : nil)
                }
                if line.elementsEqual("quiet".utf8) { self.playback(false) }
            }
        }
    }

    private func startMenuSpeaker() throws {
        do { try startSpeaker() } catch let error as Failure where options.selection?.engine.directory != nil {
            // A changed or missing drop-in invalidates the menu's selection.
            throw error
        } catch {
            speakerFailed()
        }
    }

    private func speakerFailed() {
        stopSpeaker()
        guard let fallback else { return shutdown(1, failure: "player_error") }
        // Consume the fallback before launch. Pending writes belong to the old
        // pipe and are never retried against the replacement.
        self.fallback = nil
        options.selection = fallback
        options.mode = "complete"
        key = ""
        do { try startSpeaker() } catch { return shutdown(1, failure: "player_error") }
        reportFallback = true
    }

    private func muteCurrentReply() {
        muted = true
        stopSpeaker()
        status()
    }

    private func control(_ data: Data) throws {
        let command = try JSONDecoder().decode(Control.self, from: data)
        if command.type == "stop_speaking", capture != nil {
            muteCurrentReply()
            return
        }
        guard let selection = command.selection, let barge = command.barge_in else {
            throw Failure("Invalid menu settings.")
        }
        fallback = try command.fallback_voice.map { voice in
            guard let local = SpeechEngine.say.select(voice: voice) else {
                throw Failure("Invalid fallback voice.")
            }
            return local
        }
        bargeIn = barge
        let wasEnabled = voiceBargeIn
        voiceBargeIn = barge && command.voice_barge_in == true && selection.engine.directory == nil
        let mode = command.mode ?? "complete"
        // Toggling either interruption mode leaves both processes and the
        // current queue in place.
        if options.selection != selection || options.mode != mode || key != (command.api_key ?? "") {
            stopSpeaker()
            reportFallback = false
            options.selection = selection
            options.mode = mode
            key = command.api_key ?? ""
            if !muted { try startMenuSpeaker() }
        }
        if capture == nil { try startCapture(Pipe()) }
        if wasEnabled != voiceBargeIn { monitorPlayback(speaking) }
        status()
    }

    private struct Event: Decodable {
        let type: String
        let playback: UInt64?
        let time: UInt64?
    }

    private func forward(_ line: Data) throws {
        let event = try JSONDecoder().decode(Event.self, from: line)
        if event.type == "voice_stop" {
            guard let route, playbackToken != 0, event.playback == playbackToken,
                let time = event.time, time >= playbackToken
            else { return }
            route.confirm { [weak self, weak route] verified in
                guard let self, let route, self.route === route, self.playbackToken == event.playback,
                    !self.stopping, self.speaking, self.bargeIn, self.voiceBargeIn
                else { return }
                guard verified else {
                    self.monitorPlayback(false)
                    return
                }
                let now = DispatchTime.now().uptimeNanoseconds
                guard now >= time, now - time < 500_000_000 else { return }
                self.activity.debug("Voice stop accepted")
                self.muteCurrentReply()
            }
            return
        }
        if event.type == "request_started" {
            if voiceBargeIn { activity.debug("Skydive request received") }
            monitorPlayback(false)
            if muted {
                try startMenuSpeaker()
                muted = false
                status()
            }
            if !bargeIn || options.selection?.engine.supportsBargeIn != true { return }
        }
        guard !muted, let input else { return }
        guard slots.wait(timeout: .now()) == .success else { throw Failure("Speech queue full.") }
        // Keep the menu responsive even if playback stalls.
        writer.async {
            defer { self.slots.signal() }
            do { try input.write(contentsOf: line + Data([10])) } catch {
                DispatchQueue.main.async {
                    guard self.input === input else { return }
                    self.speakerFailed()
                    self.status()
                }
            }
        }
    }

    private func readLines(
        _ source: FileHandle, limit: Int, onEnd: @escaping @Sendable () -> Void = {},
        receive: @escaping @Sendable (Data) throws -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            var pending = Data()
            do {
                // Read the bytes already in the pipe. A fixed-count read
                // can wait for the next request before delivering this one.
                while true {
                    let data = source.availableData
                    if data.isEmpty { break }
                    pending.append(data)
                    while let end = pending.firstIndex(of: 10) {
                        let line = pending[..<end]
                        guard line.count <= limit else { throw Failure("Oversized event.") }
                        try DispatchQueue.main.sync {
                            if !self.stopping { try receive(line) }
                        }
                        pending.removeSubrange(...end)
                    }
                    guard pending.count <= limit else { throw Failure("Oversized event.") }
                }
                DispatchQueue.main.async { onEnd() }
            } catch {
                DispatchQueue.main.async { self.shutdown(1) }
            }
        }
    }

    private func loseVoiceControl() {
        guard let channel = voiceControl else { return }
        voiceControl = nil
        route = nil
        playbackToken = 0
        try? channel.close()
        sendStatus("voice_unavailable")
    }

    // Every new playback gets its own monotonic token. Invalidate it on
    // this queue before any subsequent request or renderer can take over.
    private func monitorPlayback(_ active: Bool) {
        guard active, voiceBargeIn, listening, !muted, !stopping, voiceControl != nil,
            let outputPID
        else {
            route = nil
            setToken(0)
            return
        }
        guard route == nil else { return }
        let watch = PlaybackRoute(pid: outputPID, provider: routeProvider)
        route = watch
        watch.start { [weak self, weak watch] verified in
            guard let self, let watch, self.route === watch else { return }
            guard verified else {
                self.monitorPlayback(false)
                return
            }
            self.setToken(DispatchTime.now().uptimeNanoseconds)
        }
    }

    private func setToken(_ token: UInt64) {
        guard let control = voiceControl, playbackToken != token else { return }
        playbackToken = token
        var value = playbackToken
        guard write(control.fileDescriptor, &value, 8) == 8 else {
            loseVoiceControl()
            return
        }
        if token != 0 { activity.debug("Voice playback armed") } else { activity.debug("Voice playback disarmed") }
    }

    private func playback(_ active: Bool, output: pid_t? = nil) {
        // The player can start and finish before capture's separate diagnostic
        // pipe announces readiness. Keep only its latest state until then.
        guard !stopping, speaking != active else { return }
        speaking = active
        outputPID = active ? output : nil
        monitorPlayback(active)
        if listening { sendStatus(active ? "speaking" : "quiet") }
    }

    private func status() {
        guard listening else { return }
        let state = reportFallback ? "fallback" : (muted ? "muted" : "listening")
        reportFallback = false
        sendStatus(state)
    }

    private func sendStatus(_ state: String) {
        do { try FileHandle.standardOutput.write(contentsOf: Data("{\"state\":\"\(state)\"}\n".utf8)) } catch {
            shutdown(0)
        }
    }

    private func stopSpeaker() {
        guard let process = speaker else { return }
        speaker = nil
        playback(false)
        input = nil
        process.stop(grace: 1, includeChildren: true)
    }

    private func shutdown(_ code: Int32, failure: String = "error") {
        guard !stopping else { return }
        stopping = true
        stopSpeaker()
        capture?.stop(grace: 6)
        if options.service, code != 0 {
            try? FileHandle.standardOutput.write(contentsOf: Data("{\"state\":\"\(failure)\"}\n".utf8))
        }
        exit(code)
    }
}
