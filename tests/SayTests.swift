import Foundation

private let fixture = Bundle.main.executableURL!
private let request = #"{"type":"request_started","id":"task","source":"typed"}"#
private let spoken = #"{"type":"request_started","id":"voice","source":"spoken_summary"}"#

private func response(_ text: String, id: String = "a", delta: Bool = false) -> String {
    let event = ["type": delta ? "assistant_delta" : "assistant_response", "id": id, "text": text]
    return String(decoding: try! JSONEncoder().encode(event), as: UTF8.self)
}

// This test executable also plays the part of /usr/bin/say. No audio device is used.
private func fakeSay() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    precondition(args.count == 4 && args[0] == "-v" && args.suffix(2) == ["-f", "-"])
    let path = args[1]
    if path.hasSuffix("/closed") {
        close(STDIN_FILENO)
        return
    }
    signal(SIGTERM, SIG_IGN)
    let text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    if text == "failure" { exit(17) }
    let log = FileHandle(forWritingAtPath: path)!
    log.seekToEndOfFile()
    log.write(try JSONEncoder().encode(text) + Data([10]))
    log.closeFile()
    if text == "old" {
        // A stubborn process forces the adapter to use its bounded kill path.
        for _ in 0..<500 {
            if FileManager.default.fileExists(atPath: path + ".release") { return }
            usleep(10_000)
        }
        exit(18)
    }
}

private func checkQueue() {
    var queue = SpeechQueue()
    queue.accept("not json")
    queue.accept(#"{"type":"assistant_response","id":true,"text":"invalid"}"#)
    queue.accept(response("Hello. ", delta: true))
    queue.accept(response("Hello. World."))
    queue.accept(response("Hello. World."))
    precondition(queue.pending == ["Hello. World."])
    precondition(!queue.accept(#"{"type":"request_started","id":"task","source":"other"}"#))
    precondition(!queue.accept(#"{"type":"request_started","id":2,"source":"typed"}"#))
    precondition(queue.pending.count == 1)
    queue.accept(#"{"type":"assistant_response","id":2,"text":"numeric"}"#)
    queue.accept(response("string", id: "2"))
    precondition(queue.pending.suffix(2) == ["numeric", "string"])

    var stream = SpeechQueue(stream: true)
    for chunk in ["Hello. ", "Last par", "t"] { stream.accept(response(chunk, delta: true)) }
    stream.accept(response("Hello. Last part"))
    precondition(stream.pending == ["Hello.", "Last part"])
    stream.accept(response("Café. Old", id: "b", delta: true))
    stream.accept(response("Corrected.", id: "b"))
    precondition(stream.pending.suffix(2) == ["Café.", "Corrected."])

    for bargeIn in [false, true] {
        var input = SpeechQueue(stream: true, bargeIn: bargeIn)
        input.accept(response("Old sentence. Rem", delta: true))
        precondition(input.pending == ["Old sentence."])
        precondition(input.accept(request) == bargeIn)
        input.accept(response("Old sentence. Remaining words."))
        input.accept(response("New answer.", id: "b"))
        precondition(input.pending == (bargeIn ? ["New answer."] :
                                       ["Old sentence.", "Remaining words.", "New answer."]))
    }

    var early = SpeechQueue(early: true)
    let provisional = #"{"type":"assistant_delta","phase":"provisional","id":"draft","text":"Dr. Vale arrived."}"#
    let cancel = #"{"type":"assistant_cancelled","id":"draft"}"#
    early.accept(provisional)
    precondition(early.pending == ["Dr. Vale arrived."])
    early.accept(response("Dr. Vale arrived. Next stop.", id: "draft"))
    precondition(early.pending == ["Dr. Vale arrived.", "Next stop."])
    var retract = SpeechQueue(early: true)
    retract.accept(provisional)
    precondition(retract.next() == "Dr. Vale arrived.")
    retract.accept(response("Keep this.", id: "other"))
    precondition(retract.accept(cancel) && retract.pending == ["Keep this."])
    var oldMode = SpeechQueue(stream: true)
    oldMode.accept(provisional)
    precondition(oldMode.pending.isEmpty)
    var crowded = SpeechQueue(early: true, limit: 2)
    crowded.accept(provisional)
    crowded.accept(#"{"type":"assistant_delta","phase":"provisional","id":"draft","text":" More."}"#)
    crowded.accept(response("Dr. Vale arrived. More. End.", id: "draft"))
    precondition(crowded.pending == ["Dr. Vale arrived.", "More. End."])

    var bounded = SpeechQueue(stream: true, limit: 2)
    bounded.accept(response("One. ", delta: true))
    bounded.accept(response("Two. ", delta: true))
    precondition(bounded.droppedChunks == 1 && bounded.pending == ["One."])
    bounded.accept(response("One. Two."))
    precondition(bounded.pending == ["One.", "Two."])
    bounded.accept(response("Full", id: "b"))
    precondition(bounded.droppedFinals == 1)
    // A request before the next process starts discards stale work.
    precondition(bounded.accept(spoken))
    bounded.accept(response("Fresh", id: "c"))
    precondition(bounded.next() == "Fresh" && bounded.next() == nil)
}

private final class Playback {
    let log: String
    private var speaker: SayStream!
    private let done = DispatchSemaphore(value: 0)
    private var result: Result<Int, SayStream.SpeechError>?

    init(_ directory: URL, bargeIn: Bool = true, timeout: TimeInterval = 4,
         executable: URL = fixture, name: String = UUID().uuidString) {
        log = directory.appendingPathComponent(name).path
        precondition(FileManager.default.createFile(atPath: log, contents: nil))
        speaker = SayStream(voice: log, bargeIn: bargeIn, executable: executable, timeout: timeout) { result in
            self.result = result
            self.done.signal()
        }
    }

    func send(_ lines: String..., finish: Bool = false) {
        DispatchQueue.main.sync {
            for line in lines { speaker.accept(line) }
            if finish { speaker.finish() }
        }
    }

    func wait(success: Bool) {
        precondition(done.wait(timeout: .now() + 3) == .success, "Playback did not finish")
        switch result! {
        case .success: precondition(success)
        case .failure(let error): precondition(!success, error.localizedDescription)
        }
    }

    var recorded: [String] {
        let lines = try! Data(contentsOf: URL(fileURLWithPath: log)).split(separator: 10)
        return lines.map { try! JSONDecoder().decode(String.self, from: $0) }
    }
}

private func checkPlayback(_ directory: URL) {
    for bargeIn in [true, false] {
        let runner = Playback(directory, bargeIn: bargeIn)
        runner.send(response("old"))
        for _ in 0..<200 {
            if !runner.recorded.isEmpty { break }
            usleep(10_000)
        }
        precondition(runner.recorded == ["old"])
        let start = DispatchTime.now()
        runner.send(response("queued", id: "b"), spoken, response("new", id: "c"), finish: true)
        if !bargeIn {
            precondition(FileManager.default.createFile(atPath: runner.log + ".release", contents: nil))
        }
        runner.wait(success: true)
        precondition(DispatchTime.now() < start + 2)
        precondition(runner.recorded == (bargeIn ? ["old", "new"] : ["old", "queued", "new"]))
    }

    let failure = Playback(directory)
    failure.send(response("failure"))
    failure.wait(success: false) // Report a child failure even with stdin still open.
    let timeout = Playback(directory, timeout: 0.2)
    timeout.send(response("old"))
    timeout.wait(success: false)
    let broken = Playback(directory, name: "closed")
    broken.send(response(String(repeating: "x", count: 1_000_000)))
    broken.wait(success: false)
    let missing = Playback(directory, executable: directory.appendingPathComponent("absent"))
    missing.send(response("missing"))
    missing.wait(success: false)
}

private func checkStandalone(_ directory: URL) throws {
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
        process.executableURL = URL(fileURLWithPath: ".build/SaySpeaker")
        process.arguments = ["--dry-run"] + args
        process.standardInput = try FileHandle(forReadingFrom: file)
        let diagnostics = Pipe()
        process.standardError = diagnostics
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        if done.wait(timeout: .now() + 4) == .timedOut {
            process.terminate()
            fatalError("File input did not reach EOF")
        }
        let message = String(decoding: diagnostics.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        precondition(process.terminationStatus == status && !message.contains("Hello"))
        if status == 0 { precondition(message == expected, message) }
    }
}

@main
enum SayTests {
    static func main() throws {
        if CommandLine.arguments.dropFirst().first == "-v" { return try fakeSay() }
        signal(SIGPIPE, SIG_IGN)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        DispatchQueue.global().async {
            checkQueue()
            checkPlayback(directory)
            try! checkStandalone(directory)
            try! FileManager.default.removeItem(at: directory)
            print("Say tests passed")
            exit(0)
        }
        dispatchMain()
    }
}
