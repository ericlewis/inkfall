import Foundation

// A menu session owns one capture process. Settings travel on stdin and
// acknowledgments on stdout. Only the selected renderer receives reply text.
private struct Control: Decodable {
    let type: String
    var tts: String?
    var voice: String?
    var api_key: String?
    var barge_in: Bool?

    var valid: Bool {
        guard type == "configure", barge_in != nil, let voice,
              !voice.hasPrefix("-"), voice.utf8.count <= 256,
              voice.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        if tts == "say" { return api_key == nil }
        return tts == "elevenlabs" && Options.validVoiceID(voice) &&
            api_key.map { !$0.isEmpty && $0.utf8.count <= 4096 &&
                $0.rangeOfCharacter(from: .controlCharacters) == nil } == true
    }
}

final class Session {
    private let tools = Tools()
    private var options: Options
    private var key = ""
    private var bargeIn = true
    private var muted = false
    private var listening = false
    private var capture: Process?
    private var speaker: Process?
    private var input: FileHandle?
    private var stopping = false
    private var signals: [DispatchSourceSignal] = []
    private let writer = DispatchQueue(label: "inkfall.speech")
    private let slots = DispatchSemaphore(value: 128)

    init(options: Options) { self.options = options }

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
            do { try startCapture(pipe) }
            catch { stopSpeaker(); throw error }
        }
    }

    private func startCapture(_ pipe: Pipe) throws {
        let process = tools.capture(pid: options.pid)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        if options.service {
            let diagnostics = Pipe()
            process.standardError = diagnostics
            readLines(diagnostics.fileHandleForReading, limit: 65536) { data in
                if data.starts(with: "listening to Skydive PID ".utf8) {
                    self.listening = true
                    self.status()
                }
            }
            readLines(pipe.fileHandleForReading, limit: 2 << 20) { try self.forward($0) }
        }
        process.terminationHandler = { child in
            DispatchQueue.main.async {
                self.capture = nil
                if self.options.service { self.shutdown(child.terminationStatus) }
                else { self.captureExit = child.terminationStatus; self.finishCLI() }
            }
        }
        try process.run()
        capture = process
    }

    private var captureExit: Int32?
    private var speechExit: Int32?

    private func finishCLI() {
        if let captureExit, let speechExit { exit(speechExit == 0 ? captureExit : speechExit) }
    }

    private func startSpeaker(_ pipe: Pipe = Pipe()) throws {
        let process = try tools.speaker(options, key: key)
        process.standardInput = pipe
        process.terminationHandler = { child in
            DispatchQueue.main.async {
                guard self.speaker === child else { return }
                self.speaker = nil
                if self.options.service || child.terminationStatus != 0 {
                    self.shutdown(child.terminationStatus == 0 ? 1 : child.terminationStatus)
                } else {
                    self.speechExit = child.terminationStatus
                    self.finishCLI()
                }
            }
        }
        try process.run()
        speaker = process
        if options.service { input = pipe.fileHandleForWriting }
    }

    private func control(_ data: Data) throws {
        let c = try JSONDecoder().decode(Control.self, from: data)
        if c.type == "stop_speaking", capture != nil {
            muted = true
            stopSpeaker()
            status()
            return
        }
        guard c.valid, let renderer = c.tts, let voice = c.voice, let barge = c.barge_in else {
            throw Failure("Invalid menu settings.")
        }
        bargeIn = barge
        // Toggling barge-in only gates future request events. Don't restart
        // either process or discard the queue when that setting changes.
        if options.tts != renderer || options.voice != voice || key != (c.api_key ?? "") {
            stopSpeaker()
            options.tts = renderer
            options.mode = "complete"
            options.voice = voice
            key = c.api_key ?? ""
            if !muted { try startSpeaker() }
        }
        if capture == nil { try startCapture(Pipe()) }
        status()
    }

    private struct Event: Decodable { let type: String }

    private func forward(_ line: Data) throws {
        let event = try JSONDecoder().decode(Event.self, from: line)
        if event.type == "request_started" {
            if muted {
                try startSpeaker()
                muted = false
                status()
            }
            if !bargeIn { return }
        }
        guard !muted, let input else { return }
        guard slots.wait(timeout: .now()) == .success else { throw Failure("Speech queue full.") }
        // Keep the menu responsive even if playback stalls.
        writer.async {
            defer { self.slots.signal() }
            do { try input.write(contentsOf: line + Data([10])) }
            catch {
                DispatchQueue.main.async {
                    if self.input === input { self.shutdown(1) }
                }
            }
        }
    }

    private func readLines(_ source: FileHandle, limit: Int, onEnd: @escaping () -> Void = {},
                           receive: @escaping (Data) throws -> Void) {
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

    private func status() {
        guard listening else { return }
        let state = muted ? "muted" : "listening"
        do { try FileHandle.standardOutput.write(contentsOf: Data("{\"state\":\"\(state)\"}\n".utf8)) }
        catch { shutdown(0) }
    }

    private func stopSpeaker() {
        guard let process = speaker else { return }
        speaker = nil
        input = nil
        stop(process, grace: 1, includeChildren: true)
    }

    private func stop(_ process: Process, grace: TimeInterval, includeChildren: Bool = false) {
        guard process.isRunning else { return }
        // Foundation creates a process group. Only signal a group if it
        // belongs to this speaker, including its active /usr/bin/say child.
        let pid = process.processIdentifier
        let target = includeChildren && getpgid(pid) == pid ? -pid : pid
        kill(target, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) {
            if process.isRunning { kill(target, SIGKILL) }
        }
        process.waitUntilExit()
    }

    private func shutdown(_ code: Int32) {
        guard !stopping else { return }
        stopping = true
        stopSpeaker()
        if let capture { stop(capture, grace: 6) }
        if options.service, code != 0 {
            try? FileHandle.standardOutput.write(contentsOf: Data("{\"state\":\"error\"}\n".utf8))
        }
        exit(code)
    }
}
