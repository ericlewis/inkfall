import Foundation
import TestSupport
import Testing

@testable import ElevenLabsSpeaker

private final class AudioRecorder: @unchecked Sendable {
    var samples = Data()
    var onAudio: (@Sendable () -> Void)?
    var stops = 0
}

private final class FakeAudioOutput: AudioOutput, @unchecked Sendable {
    let recorder: AudioRecorder

    init(recorder: AudioRecorder) {
        self.recorder = recorder
    }

    deinit {
        recorder.stops += 1
    }

    func append(pcm: Data) throws {
        #expect(!pcm.isEmpty && pcm.count.isMultiple(of: 2))
        recorder.samples.append(pcm)
        if let callback = recorder.onAudio {
            recorder.onAudio = nil
            DispatchQueue.main.async(execute: callback)
        }
    }

    func whenPlayed(_ completion: @escaping @Sendable () -> Void) {
        DispatchQueue.main.async(execute: completion)
    }
}

// No request leaves this process. In the default test the first transfer
// stays open until the adapter cancels it.
private final class MockEndpoint: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var recordedTexts = [String]()

    static func reset() {
        lock.withLock { recordedTexts.removeAll() }
    }

    static var texts: [String] {
        lock.withLock { recordedTexts }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        #expect(
            url.absoluteString
                == "https://api.elevenlabs.io/v1/text-to-speech/test_voice/stream?output_format=pcm_24000")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "xi-api-key") == "fake")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        var bytes = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 512)
            while true {
                let size = stream.read(&buffer, maxLength: 512)
                #expect(size >= 0)
                if size == 0 { break }
                bytes.append(contentsOf: buffer.prefix(size))
            }
        }
        let body = try! JSONSerialization.jsonObject(with: bytes) as! [String: String]
        let text = body["text"]!
        #expect(body == ["text": text, "model_id": "eleven_flash_v2_5"])
        Self.lock.withLock { Self.recordedTexts.append(text) }
        let response = HTTPURLResponse(
            url: url, statusCode: text == "denied" ? 401 : 200,
            httpVersion: nil, headerFields: ["Content-Type": text == "wrong-format" ? "audio/mpeg" : "audio/pcm"])!
        client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: Data([1]))
        if text != "short" {
            client!.urlProtocol(self, didLoad: Data([2, 3, 4]))
        }
        if text != "default" { client!.urlProtocolDidFinishLoading(self) }
    }

    override func stopLoading() {}
}

@Suite("ElevenLabs Speaker", .serialized)
struct ElevenLabsTests {
    private static let input = #"""
        not json
        {"type":"assistant_delta","id":"x","text":"Hello\nthere!"}
        {"type":"assistant_response","id":"x","text":"Hello\nthere!"}
        {"type":"assistant_response","id":"x","text":"Hello\nthere!"}
        {"type":"assistant_response","id":"y","text":" "}
        {"type":"assistant_response","id":"z","text":"Café"}
        """#

    @MainActor
    private func runStreamScenario(_ scenario: String, source: String? = nil) async {
        MockEndpoint.reset()
        let recorder = AudioRecorder()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockEndpoint.self]
        let bargeIn = scenario == "default"
        let testRequest = bargeIn || scenario == "no-barge-in"

        let result: Result<Int, SpeechError> = await withCheckedContinuation { continuation in
            let stream: ElevenLabsStream
            let makePlayer: () throws -> any AudioOutput = { FakeAudioOutput(recorder: recorder) }
            if scenario == "no-barge-in" {
                stream = ElevenLabsStream(
                    voice: "test_voice", key: "fake", bargeIn: false,
                    configuration: config, makePlayer: makePlayer
                ) {
                    continuation.resume(returning: $0)
                }
            } else {
                stream = ElevenLabsStream(
                    voice: "test_voice", key: "fake",
                    configuration: config, makePlayer: makePlayer
                ) {
                    continuation.resume(returning: $0)
                }
            }
            if testRequest, let source {
                recorder.onAudio = {
                    stream.accept(#"{"type":"request_started","id":"request","source":"\#(source)"}"#)
                    #expect(recorder.stops == (bargeIn ? 1 : 0))
                    let line = #"{"type":"assistant_response","id":"c","text":"Résumé\nsecond"}"#
                    stream.accept(line)
                    stream.accept(line)
                    stream.finish()
                }
            }
            stream.accept(#"{"type":"assistant_delta","id":"a","text":"draft"}"#)
            stream.accept(#"{"type":"assistant_response","id":"a","text":"\#(scenario)"}"#)
            stream.accept(#"{"type":"assistant_response","id":"b","text":"queued"}"#)
            if !testRequest { stream.finish() }
        }

        switch result {
        case .success(let count):
            #expect(testRequest && count == 3)
            let expected = bargeIn ? [scenario, "Résumé\nsecond"] : [scenario, "queued", "Résumé\nsecond"]
            #expect(MockEndpoint.texts == expected)
            #expect(recorder.samples == Data(expected.flatMap { _ in [1, 2, 3, 4] }))
        case .failure(let error):
            #expect(["denied", "short", "wrong-format"].contains(scenario))
            #expect(error.localizedDescription.contains(scenario == "denied" ? "401" : "PCM"))
            #expect(recorder.samples.isEmpty)
        }
    }

    @Test(arguments: ["default", "no-barge-in"])
    func streamBargeIn(_ scenario: String) async {
        for source in ["typed", "spoken_summary"] {
            await runStreamScenario(scenario, source: source)
        }
    }

    @Test(arguments: ["short", "denied", "wrong-format"])
    func streamErrors(_ scenario: String) async {
        await runStreamScenario(scenario)
    }

    @discardableResult
    private func runCLI(
        _ binary: String, _ args: [String], body: String = "",
        expected: Int32 = 0
    ) throws -> (out: String, err: String) {
        let child = Process()
        child.executableURL = TestProducts.executable(binary)
        child.environment = [:]
        child.arguments = args
        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        child.standardInput = stdin
        child.standardOutput = stdout
        child.standardError = stderr
        let done = DispatchSemaphore(value: 0)
        child.terminationHandler = { _ in done.signal() }
        try child.run()
        if !body.isEmpty { try stdin.fileHandleForWriting.write(contentsOf: Data(body.utf8)) }
        try stdin.fileHandleForWriting.close()
        if done.wait(timeout: .now() + 5) == .timedOut {
            child.terminate()
            Issue.record("\(binary) timed out for \(args)")
            return ("", "")
        }
        let out = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let err = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(child.terminationStatus == expected, "\(binary) failed for \(args): \(err)")
        #expect(!out.contains("Hello") && !err.contains("Hello"))
        return (out, err)
    }

    @Test func standaloneCLI() throws {
        signal(SIGPIPE, SIG_IGN)
        let name = "ElevenLabsSpeaker"
        let help = try runCLI(name, ["--help"])
        #expect(help.out.contains("--no-barge-in"))
        let cli = try runCLI(
            "inkfall", ["--stdin", "--tts", "elevenlabs", "--voice", "demo", "--dry-run"],
            body: Self.input)
        let speaker = try runCLI(name, ["--no-barge-in", "--dry-run"], body: Self.input)
        for result in [cli, speaker] {
            #expect(result.out.isEmpty && result.err.contains("Prepared 2 requests"))
        }
        for args in [[], ["--voice", "demo"], ["--dry-run", "--voice", "../bad"]] {
            try runCLI(name, args, body: Self.input, expected: 2)
        }
    }
}
