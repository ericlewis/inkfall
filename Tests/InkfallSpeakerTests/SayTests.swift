import Foundation
@testable import SaySpeaker
import Testing
import TestSupport

private let request = #"{"type":"request_started","id":"task","source":"typed"}"#
private let spoken = #"{"type":"request_started","id":"voice","source":"spoken_summary"}"#

private func response(_ text: String, id: String = "a", delta: Bool = false) -> String {
    let event = ["type": delta ? "assistant_delta" : "assistant_response", "id": id, "text": text]
    return String(decoding: try! JSONEncoder().encode(event), as: UTF8.self)
}

@MainActor
private final class Playback {
    let log: String
    private var speaker: SayStream!
    private var result: Result<Int, SayStream.SpeechError>?
    private var waiters: [CheckedContinuation<Result<Int, SayStream.SpeechError>, Never>] = []

    init(_ directory: URL, bargeIn: Bool = true, timeout: TimeInterval = 4,
         executable: URL = TestProducts.executable("TestHelper"), name: String = UUID().uuidString) {
        log = directory.appendingPathComponent(name).path
        precondition(FileManager.default.createFile(atPath: log, contents: nil))
        speaker = SayStream(voice: log, bargeIn: bargeIn, executable: executable, timeout: timeout) { result in
            MainActor.assumeIsolated {
                self.result = result
                for waiter in self.waiters { waiter.resume(returning: result) }
                self.waiters.removeAll()
            }
        }
    }

    func send(_ lines: String..., finish: Bool = false) {
        for line in lines { speaker.accept(line) }
        if finish { speaker.finish() }
    }

    func wait(success: Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
        let finalResult: Result<Int, SayStream.SpeechError>
        if let result {
            finalResult = result
        } else {
            finalResult = await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        }
        switch finalResult {
        case .success:
            #expect(success, sourceLocation: sourceLocation)
        case .failure(let error):
            #expect(!success, "\(error.localizedDescription)", sourceLocation: sourceLocation)
        }
    }

    var recorded: [String] {
        let lines = try! Data(contentsOf: URL(fileURLWithPath: log)).split(separator: 10)
        return lines.map { try! JSONDecoder().decode(String.self, from: $0) }
    }
}

@Suite("Say Speaker")
struct SayTests {
    @Test func speechQueue() {
        var queue = SpeechQueue()
        queue.accept("not json")
        queue.accept(#"{"type":"assistant_response","id":true,"text":"invalid"}"#)
        queue.accept(response("Hello. ", delta: true))
        queue.accept(response("Hello. World."))
        queue.accept(response("Hello. World."))
        #expect(queue.pending == ["Hello. World."])
        let acceptedOther = queue.accept(#"{"type":"request_started","id":"task","source":"other"}"#)
        #expect(!acceptedOther)
        let acceptedNumericRequest = queue.accept(#"{"type":"request_started","id":2,"source":"typed"}"#)
        #expect(!acceptedNumericRequest)
        #expect(queue.pending.count == 1)
        queue.accept(#"{"type":"assistant_response","id":2,"text":"numeric"}"#)
        queue.accept(response("string", id: "2"))
        #expect(Array(queue.pending.suffix(2)) == ["numeric", "string"])

        var stream = SpeechQueue(stream: true)
        for chunk in ["Hello. ", "Last par", "t"] { stream.accept(response(chunk, delta: true)) }
        stream.accept(response("Hello. Last part"))
        #expect(stream.pending == ["Hello.", "Last part"])
        stream.accept(response("Café. Old", id: "b", delta: true))
        stream.accept(response("Corrected.", id: "b"))
        #expect(Array(stream.pending.suffix(2)) == ["Café.", "Corrected."])

        for bargeIn in [false, true] {
            var input = SpeechQueue(stream: true, bargeIn: bargeIn)
            input.accept(response("Old sentence. Rem", delta: true))
            #expect(input.pending == ["Old sentence."])
            let interrupted = input.accept(request)
            #expect(interrupted == bargeIn)
            input.accept(response("Old sentence. Remaining words."))
            input.accept(response("New answer.", id: "b"))
            #expect(input.pending == (bargeIn ? ["New answer."] :
                                      ["Old sentence.", "Remaining words.", "New answer."]))
        }

        var early = SpeechQueue(early: true)
        let provisional = #"{"type":"assistant_delta","phase":"provisional","id":"draft","text":"Dr. Vale arrived."}"#
        let cancel = #"{"type":"assistant_cancelled","id":"draft"}"#
        early.accept(provisional)
        #expect(early.pending == ["Dr. Vale arrived."])
        early.accept(response("Dr. Vale arrived. Next stop.", id: "draft"))
        #expect(early.pending == ["Dr. Vale arrived.", "Next stop."])
        var retract = SpeechQueue(early: true)
        retract.accept(provisional)
        let firstEarly = retract.next()
        #expect(firstEarly == "Dr. Vale arrived.")
        retract.accept(response("Keep this.", id: "other"))
        let cancelled = retract.accept(cancel)
        #expect(cancelled && retract.pending == ["Keep this."])
        var oldMode = SpeechQueue(stream: true)
        oldMode.accept(provisional)
        #expect(oldMode.pending.isEmpty)
        var crowded = SpeechQueue(early: true, limit: 2)
        crowded.accept(provisional)
        crowded.accept(#"{"type":"assistant_delta","phase":"provisional","id":"draft","text":" More."}"#)
        crowded.accept(response("Dr. Vale arrived. More. End.", id: "draft"))
        #expect(crowded.pending == ["Dr. Vale arrived.", "More. End."])

        var bounded = SpeechQueue(stream: true, limit: 2)
        bounded.accept(response("One. ", delta: true))
        bounded.accept(response("Two. ", delta: true))
        #expect(bounded.droppedChunks == 1 && bounded.pending == ["One."])
        bounded.accept(response("One. Two."))
        #expect(bounded.pending == ["One.", "Two."])
        bounded.accept(response("Full", id: "b"))
        #expect(bounded.droppedFinals == 1)
        // A request before the next process starts discards stale work.
        let flushed = bounded.accept(spoken)
        #expect(flushed)
        bounded.accept(response("Fresh", id: "c"))
        let fresh = bounded.next()
        let empty = bounded.next()
        #expect(fresh == "Fresh" && empty == nil)
    }

    @Test @MainActor func playback() async throws {
        signal(SIGPIPE, SIG_IGN)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        for bargeIn in [true, false] {
            let runner = Playback(directory, bargeIn: bargeIn)
            runner.send(response("old"))
            for _ in 0..<200 {
                if !runner.recorded.isEmpty { break }
                try? await Task.sleep(for: .milliseconds(10))
            }
            #expect(runner.recorded == ["old"])
            let start = DispatchTime.now()
            runner.send(response("queued", id: "b"), spoken, response("new", id: "c"), finish: true)
            if !bargeIn {
                #expect(FileManager.default.createFile(atPath: runner.log + ".release", contents: nil))
            }
            await runner.wait(success: true)
            #expect(DispatchTime.now() < start + 2)
            #expect(runner.recorded == (bargeIn ? ["old", "new"] : ["old", "queued", "new"]))
        }

        let failure = Playback(directory)
        failure.send(response("failure"))
        await failure.wait(success: false) // Report a child failure even with stdin still open.
        let timeout = Playback(directory, timeout: 0.2)
        timeout.send(response("old"))
        await timeout.wait(success: false)
        let broken = Playback(directory, name: "closed")
        broken.send(response(String(repeating: "x", count: 1_000_000)))
        await broken.wait(success: false)
        let missing = Playback(directory, executable: directory.appendingPathComponent("absent"))
        missing.send(response("missing"))
        await missing.wait(success: false)
    }

    @Test func standaloneCLI() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let file = directory.appendingPathComponent("input")
        let text = response("Hello. ", delta: true) + "\n" + response("Hello. Last.")
        try Data(text.utf8).write(to: file)
        for (args, status, expected) in [
            (["--mode", "complete"], Int32(0), "accepted 1 utterance\n"),
            (["--mode", "stream", "--no-barge-in"], 0, "accepted 2 utterances\n"),
            (["--mode", "bad"], 2, ""),
            (["--voice"], 2, "")
        ] {
            let process = Process()
            process.executableURL = TestProducts.executable("SaySpeaker")
            process.arguments = ["--dry-run"] + args
            process.standardInput = try FileHandle(forReadingFrom: file)
            let diagnostics = Pipe()
            process.standardError = diagnostics
            let done = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in done.signal() }
            try process.run()
            if done.wait(timeout: .now() + 4) == .timedOut {
                process.terminate()
                Issue.record("File input did not reach EOF")
                return
            }
            let message = String(decoding: diagnostics.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            #expect(process.terminationStatus == status && !message.contains("Hello"))
            if status == 0 { #expect(message == expected) }
        }
    }
}
