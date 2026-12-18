import Foundation

private struct SpeechEvent: Decodable {
    enum ID: Decodable, Hashable {
        case string(String)
        case number(Int)

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let id = try? value.decode(String.self) { self = .string(id) }
            else { self = .number(try value.decode(Int.self)) }
        }
    }

    let type: String
    let id: ID
    let text: String?
    let source: String?
}

// Keep space for completed lines. A rejected sentence remains part of the
// unsent suffix, so its final response can still deliver it.
struct SpeechQueue {
    private struct Partial {
        var queued = ""
        var remainder = ""

        var sentence: Substring? {
            guard let end = remainder.indices.first(where: { index in
                guard ".!?".contains(remainder[index]) else { return false }
                let next = remainder.index(after: index)
                return next == remainder.endIndex || remainder[next].isWhitespace
            }) else { return nil }
            return remainder[...end]
        }
    }

    private let stream: Bool
    private let bargeIn: Bool
    private let limit: Int
    private var completed = Set<SpeechEvent.ID>()
    private var partials = [SpeechEvent.ID: Partial]()
    private(set) var pending = [String]()
    private(set) var droppedChunks = 0
    private(set) var droppedFinals = 0

    init(stream: Bool = false, bargeIn: Bool = true, limit: Int = 128) {
        self.stream = stream
        self.bargeIn = bargeIn
        self.limit = limit
    }

    // Returns true only for a new request that should stop active playback.
    @discardableResult
    mutating func accept(_ line: String) -> Bool {
        guard let event = try? JSONDecoder().decode(SpeechEvent.self, from: Data(line.utf8)) else {
            return false
        }
        if event.type == "request_started" {
            guard bargeIn, case let .string(id) = event.id, !id.isEmpty,
                  event.source == "typed" || event.source == "spoken_summary" else { return false }
            completed.formUnion(partials.keys)
            partials.removeAll()
            pending.removeAll()
            return true
        }
        guard let text = event.text, !text.isEmpty, !completed.contains(event.id) else { return false }
        if event.type == "assistant_delta", stream {
            var partial = partials.removeValue(forKey: event.id) ?? Partial()
            partial.remainder += text
            while let sentence = partial.sentence {
                guard pending.count < max(1, limit / 2) else {
                    droppedChunks += 1
                    break
                }
                pending.append(sentence.trimmingCharacters(in: .whitespacesAndNewlines))
                partial.queued += sentence
                partial.remainder.removeSubrange(..<sentence.endIndex)
            }
            partials[event.id] = partial
        } else if event.type == "assistant_response" {
            completed.insert(event.id)
            let prefix = partials.removeValue(forKey: event.id)?.queued ?? ""
            let unsent = text.hasPrefix(prefix) ? String(text.dropFirst(prefix.count)) : text
            let trimmed = unsent.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return false }
            if pending.count < limit { pending.append(stream ? trimmed : text) }
            else { droppedFinals += 1 }
        }
        return false
    }

    mutating func next() -> String? {
        pending.isEmpty ? nil : pending.removeFirst()
    }
}

// The main queue owns playback, including process registration and cancellation.
// Large text writes run separately so a blocked child cannot prevent an interrupt.
final class SayStream {
    private let executable: URL
    private let voice: String?
    private let dryRun: Bool
    private let timeout: TimeInterval
    private let completion: (Result<Int, SpeechError>) -> Void
    private var queue: SpeechQueue
    private var active: Process?
    private var cancelled = false
    private var closed = false
    private var error: SpeechError?
    private var count = 0

    struct SpeechError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    init(voice: String? = nil, stream: Bool = false, bargeIn: Bool = true, dryRun: Bool = false,
         executable: URL = URL(fileURLWithPath: "/usr/bin/say"), timeout: TimeInterval = 600,
         completion: @escaping (Result<Int, SpeechError>) -> Void) {
        self.voice = voice
        self.dryRun = dryRun
        self.executable = executable
        self.timeout = timeout
        self.completion = completion
        queue = SpeechQueue(stream: stream, bargeIn: bargeIn)
    }

    func accept(_ line: String) {
        guard !closed else { return }
        if queue.accept(line) { stopActive() }
        if queue.droppedFinals > 0 { closed = true }
        playNext()
    }

    func finish() {
        closed = true
        playNext()
    }

    func stop() {
        closed = true
        queue = SpeechQueue()
        stopActive()
        playNext()
    }

    private func stopActive() {
        guard let process = active, !cancelled else { return }
        cancelled = true
        if process.isRunning { process.terminate() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    private func playNext() {
        guard active == nil else { return }
        if let error { return completion(.failure(error)) }
        while let text = queue.next() {
            count += 1
            if dryRun { continue }
            return speak(text)
        }
        guard closed else { return }
        if queue.droppedChunks > 0 || queue.droppedFinals > 0 {
            completion(.failure(SpeechError("speech queue dropped \(queue.droppedChunks) chunks and \(queue.droppedFinals) finalized segments")))
        } else {
            completion(.success(count))
        }
    }

    private func speak(_ text: String) {
        let process = Process()
        process.executableURL = executable
        process.arguments = (voice.map { ["-v", $0] } ?? []) + ["-f", "-"]
        let input = Pipe()
        process.standardInput = input
        let done = DispatchGroup()
        done.enter()
        process.terminationHandler = { _ in done.leave() }
        do { try process.run() }
        catch {
            done.leave()
            return completion(.failure(SpeechError("Could not launch macOS speech.")))
        }
        active = process
        cancelled = false
        done.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let handle = input.fileHandleForWriting
            let written = (try? handle.write(contentsOf: Data(text.utf8))) != nil
            try? handle.close()
            DispatchQueue.main.async {
                if !written && !self.cancelled {
                    self.error = SpeechError("Could not write to macOS speech.")
                    self.stopActive()
                }
                done.leave()
            }
        }
        done.notify(queue: .main) {
            self.active = nil
            if !self.cancelled, process.terminationStatus != 0 {
                self.error = SpeechError("speech failed with status \(process.terminationStatus)")
            }
            self.playNext()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self, weak process] in
            guard let self, let process, self.active === process, !self.cancelled else { return }
            self.error = SpeechError("macOS speech timed out.")
            self.stopActive()
        }
    }
}
