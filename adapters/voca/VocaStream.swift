import Foundation

// Keep one sentence of lookahead while the previous one plays. The main queue
// owns the state. Only the serial worker touches the model and phonemizer.
final class VocaStream {
    struct Chunk {
        let pcm: Data
        let more: Bool
    }

    private let worker = DispatchQueue(label: "inkfall.voca.synthesis", qos: .userInitiated)
    private let render: (String?) throws -> Chunk
    private let bargeIn: Bool
    private let play: (Data, @escaping () -> Void) throws -> Void
    private let stop: () -> Void
    private let finish: (Bool, Int) -> Void
    private var seen = Set<String>()
    private var history = [String]()
    private var pending = [String]()
    private var generation = 0
    private var rendering = false
    private var playing = false
    private var more = false
    private var prepared: Data?
    private var closed = false
    private var finished = false
    private var count = 0

    init(bargeIn: Bool, render: @escaping (String?) throws -> Chunk,
         play: @escaping (Data, @escaping () -> Void) throws -> Void,
         stop: @escaping () -> Void, finish: @escaping (Bool, Int) -> Void) {
        self.bargeIn = bargeIn
        self.render = render
        self.play = play
        self.stop = stop
        self.finish = finish
    }

    func accept(_ line: String) {
        guard !closed, !finished,
              let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let id = event["id"] as? String, !id.isEmpty else { return }
        if event["type"] as? String == "request_started" {
            if bargeIn, let source = event["source"] as? String, ["typed", "spoken_summary"].contains(source) {
                generation &+= 1
                stop()
                playing = false
                pending.removeAll()
                prepared = nil
                more = false
            }
            return
        }
        guard event["type"] as? String == "assistant_response", let text = event["text"] as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              seen.insert(id).inserted else { return }
        guard text.utf8.count <= 65_536, pending.count < 128 else { return end(false) }
        history.append(id)
        if history.count > 2048 { seen.remove(history.removeFirst()) }
        pending.append(text)
        advance()
    }

    func close() {
        closed = true
        advance()
    }

    private func end(_ success: Bool) {
        guard !finished else { return }
        finished = true
        stop()
        finish(success, count)
    }

    private func advance() {
        guard !finished else { return }
        let current = generation
        if !playing, let pcm = prepared {
            prepared = nil
            playing = true
            count += 1
            do {
                try play(pcm) {
                    DispatchQueue.main.async {
                        guard current == self.generation else { return }
                        self.playing = false
                        self.advance()
                    }
                }
            } catch { return end(false) }
        }
        guard !rendering, prepared == nil else { return }
        guard more || !pending.isEmpty else {
            if closed && !playing { end(true) }
            return
        }
        // nil asks for the rest of the current line. After an interruption,
        // the next non-nil input replaces all remaining model work.
        let text = more ? nil : pending.removeFirst()
        rendering = true
        worker.async {
            let result = Result { try self.render(text) }
            DispatchQueue.main.async {
                self.rendering = false
                if current == self.generation {
                    guard case .success(let chunk) = result else { return self.end(false) }
                    self.more = chunk.more
                    if !chunk.pcm.isEmpty { self.prepared = chunk.pcm }
                }
                self.advance()
            }
        }
    }
}
