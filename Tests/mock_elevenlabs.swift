// Compile with ElevenLabsStream.swift in place of the real audio player.
import Foundation

final class PCMPlayer {
    static var samples = Data()
    static var onAudio: (() -> Void)?
    static var stops = 0

    init() throws {}
    deinit { Self.stops += 1 }

    func append(pcm: Data) throws {
        precondition(!pcm.isEmpty && pcm.count.isMultiple(of: 2))
        Self.samples.append(pcm)
        if let callback = Self.onAudio {
            Self.onAudio = nil
            DispatchQueue.main.async(execute: callback)
        }
    }

    func whenPlayed(_ completion: @escaping () -> Void) {
        DispatchQueue.main.async(execute: completion)
    }
}

// No request leaves this process. In the default test the first transfer
// stays open until the adapter cancels it.
final class MockEndpoint: URLProtocol {
    static var texts = [String]()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        precondition(url.absoluteString == "https://api.elevenlabs.io/v1/text-to-speech/test_voice/stream?output_format=pcm_24000")
        precondition(request.httpMethod == "POST")
        precondition(request.value(forHTTPHeaderField: "xi-api-key") == "fake")
        precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        var bytes = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 512)
            while true {
                let size = stream.read(&buffer, maxLength: 512)
                precondition(size >= 0)
                if size == 0 { break }
                bytes.append(contentsOf: buffer.prefix(size))
            }
        }
        let body = try! JSONSerialization.jsonObject(with: bytes) as! [String: String]
        let text = body["text"]!
        precondition(body == ["text": text, "model_id": "eleven_flash_v2_5"])
        Self.texts.append(text)
        let response = HTTPURLResponse(url: url, statusCode: text == "denied" ? 401 : 200,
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

@main
struct MockTest {
    static func main() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockEndpoint.self]
        let scenario = CommandLine.arguments[1]
        let bargeIn = scenario == "default"
        let testRequest = bargeIn || scenario == "no-barge-in"
        let check: (Result<Int, SpeechError>) -> Void = { result in
            switch result {
            case .success(let count):
                precondition(testRequest && count == 3)
                let expected = bargeIn ? [scenario, "Résumé\nsecond"] : [scenario, "queued", "Résumé\nsecond"]
                precondition(MockEndpoint.texts == expected)
                precondition(PCMPlayer.samples == Data(expected.flatMap { _ in [1, 2, 3, 4] }))
            case .failure(let error):
                precondition(["denied", "short", "wrong-format"].contains(scenario))
                precondition(error.localizedDescription.contains(scenario == "denied" ? "401" : "PCM"))
                precondition(PCMPlayer.samples.isEmpty)
            }
            print("passed")
            exit(0)
        }
        let stream: ElevenLabsStream
        if scenario == "no-barge-in" {
            stream = ElevenLabsStream(voice: "test_voice", key: "fake", bargeIn: false,
                                      configuration: config, completion: check)
        } else {
            stream = ElevenLabsStream(voice: "test_voice", key: "fake", configuration: config, completion: check)
        }
        DispatchQueue.main.async {
            if testRequest {
                let source = CommandLine.arguments[2]
                PCMPlayer.onAudio = {
                    stream.accept(#"{"type":"request_started","id":"request","source":"\#(source)"}"#)
                    precondition(PCMPlayer.stops == (bargeIn ? 1 : 0))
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
        dispatchMain()
    }
}
