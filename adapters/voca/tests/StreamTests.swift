import Foundation

// A controlled second sentence finishes rendering after the new request.
// The old playback completion arrives late too, as it can with AVAudioEngine.
private final class Scenario {
    let bargeIn: Bool
    let source: String
    var played = [String]()
    var oldPlaybackEnded: (() -> Void)?
    var stops = 0
    var finished: (() -> Void)?

    init(bargeIn: Bool, source: String) {
        self.bargeIn = bargeIn
        self.source = source
    }

    lazy var stream = VocaStream(
        bargeIn: bargeIn, render: render, play: play, stop: { self.stops += 1 },
        finish: { success, count in
            precondition(success && count == self.played.count)
            let expected = self.bargeIn ? ["old", "new"] : ["old", "tail", "queued", "new"]
            precondition(self.played == expected)
            precondition(self.stops == (self.bargeIn ? 2 : 1)) // Including cleanup at EOF.
            self.finished?()
        })

    func start() {
        stream.accept("not JSON")
        stream.accept(#"{"type":"assistant_delta","id":"a","text":"draft"}"#)
        stream.accept(#"{"type":"assistant_response","id":"a","text":"old"}"#)
        stream.accept(#"{"type":"request_started","id":"fake","source":"other"}"#)
        stream.accept(#"{"type":"assistant_response","id":"b","text":"queued"}"#)
    }

    func render(_ text: String?) -> VocaStream.Chunk {
        if text == nil {
            DispatchQueue.main.sync {
                precondition(self.played == ["old"] && self.stops == 0)
                stream.accept(#"{"type":"request_started","id":"next","source":"\#(source)"}"#)
                precondition(stops == (bargeIn ? 1 : 0))
                let line = #"{"type":"assistant_response","id":"c","text":"new"}"#
                stream.accept(line)
                stream.accept(line)
                stream.close()
                oldPlaybackEnded?()
            }
        }
        return .init(pcm: Data((text ?? "tail").utf8), more: text == "old")
    }

    func play(_ data: Data, done: @escaping () -> Void) {
        let label = String(decoding: data, as: UTF8.self)
        played.append(label)
        if label == "old" { oldPlaybackEnded = done }
        else { done() }
    }
}

@main
struct Test {
    static func main() {
        let tests = ["spoken_summary", "typed"].flatMap { source in
            [true, false].map { Scenario(bargeIn: $0, source: source) }
        }
        let group = DispatchGroup()
        for scenario in tests {
            group.enter()
            scenario.finished = { group.leave() }
            scenario.start()
        }
        group.notify(queue: .main) { print("Voca stream tests passed"); exit(0) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { fatalError("Voca test timed out") }
        dispatchMain()
    }
}
