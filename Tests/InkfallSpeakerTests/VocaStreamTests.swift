import Foundation
import Testing
import VocaStream

// A controlled second sentence finishes rendering after the new request.
// The old playback completion arrives late too, as it can with AVAudioEngine.
private final class Scenario: @unchecked Sendable {
    let bargeIn: Bool
    let source: String
    var played = [String]()
    var oldPlaybackEnded: (@Sendable () -> Void)?
    var stops = 0
    var finished: (@Sendable () -> Void)?

    init(bargeIn: Bool, source: String) {
        self.bargeIn = bargeIn
        self.source = source
    }

    lazy var stream = VocaStream(
        bargeIn: bargeIn,
        render: { [unowned self] text in self.render(text) },
        play: { [unowned self] data, done in self.play(data, done: done) },
        stop: { [unowned self] in self.stops += 1 },
        completion: { [unowned self] success, count in
            #expect(success && count == self.played.count)
            let expected = self.bargeIn ? ["old", "new"] : ["old", "tail", "queued", "new"]
            #expect(self.played == expected)
            #expect(self.stops == (self.bargeIn ? 2 : 1)) // Including cleanup at EOF.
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
                #expect(self.played == ["old"] && self.stops == 0)
                stream.accept(#"{"type":"request_started","id":"next","source":"\#(source)"}"#)
                #expect(stops == (bargeIn ? 1 : 0))
                let line = #"{"type":"assistant_response","id":"c","text":"new"}"#
                stream.accept(line)
                stream.accept(line)
                stream.finish()
                oldPlaybackEnded?()
            }
        }
        return .init(pcm: Data((text ?? "tail").utf8), more: text == "old")
    }

    func play(_ data: Data, done: @escaping @Sendable () -> Void) {
        let label = String(decoding: data, as: UTF8.self)
        played.append(label)
        if label == "old" { oldPlaybackEnded = done }
        else { done() }
    }
}

@Suite("Voca Stream")
struct VocaStreamTests {
    @Test(arguments: ["spoken_summary", "typed"])
    func lookaheadAndBargeIn(_ source: String) async {
        for bargeIn in [true, false] {
            let scenario = Scenario(bargeIn: bargeIn, source: source)
            await withCheckedContinuation { continuation in
                scenario.finished = { continuation.resume() }
                DispatchQueue.main.async { scenario.start() }
            }
        }
    }
}
