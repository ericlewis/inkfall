import Foundation

private final class FakeSocket: SpeechSocket, @unchecked Sendable {
    typealias Message = URLSessionWebSocketTask.Message
    var state = URLSessionTask.State.suspended
    private var replies = [Message]()
    private var hanging: (@Sendable (Result<Message, Error>) -> Void)?
    var inputs = [String]()
    func resume() { state = .running }
    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        state = .completed
        // Deliver the old error after cancellation. It must not poison a new request.
        hanging?(.success(.string(#"{"type":"error"}"#)))
        hanging = nil
    }

    func send(_ message: Message, completionHandler: @escaping @Sendable (Error?) -> Void) {
        guard case .string(let json) = message else { fatalError("Expected a JSON message.") }
        let event = try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
        let request = event["response"] as! [String: Any]
        let items = request["input"] as! [[String: Any]]
        let script = (items[0]["content"] as! [[String: String]])[0]["text"]!
        precondition(items.count == 1 && request["conversation"] as? String == "none")
        inputs.append(script)
        let pcm = Data(repeating: UInt8(inputs.count), count: 4096).base64EncodedString()
        replies = [
            .string(#"{"type":"response.created"}"#),
            .string(#"{"type":"response.output_audio.delta","delta":"\#(pcm)"}"#),
        ]
        if script != "first" {
            replies.append(.string(#"{"type":"response.done","response":{"status":"completed"}}"#))
        }
        completionHandler(nil)
    }

    func receive(completionHandler: @escaping @Sendable (Result<Message, Error>) -> Void) {
        if replies.isEmpty { hanging = completionHandler } else { completionHandler(.success(replies.removeFirst())) }
    }
}

// Replace the real device player. The tests never open the microphone or speakers.
final class PCMPlayer {
    static var samples = [Data]()
    static var onFirst: (() -> Void)?
    static var stopped = 0
    init() throws {}
    func append(pcm: Data) throws {
        precondition(pcm.count.isMultiple(of: 2))
        Self.samples.append(pcm)
        if let callback = Self.onFirst {
            Self.onFirst = nil
            DispatchQueue.main.async(execute: callback)
        }
    }
    func whenPlayed(_ completion: @escaping () -> Void) {
        DispatchQueue.main.async(execute: completion)
    }
    deinit { Self.stopped += 1 }
}

final class Fixture: URLProtocol {
    static var sent = [String]()
    static var body: [String: Any] = [:]
    static var skipFinish = false
    static var httpStatus = 200
    static var mime = "audio/pcm"

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        precondition(
            url.scheme == "https" && ["api.openai.com", "openrouter.ai", "router.huggingface.co"].contains(url.host))
        precondition(url.absoluteString.hasSuffix("/audio/speech") && request.httpMethod == "POST")
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer fake-secret")
        precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let stream = request.httpBodyStream!
        stream.open()
        var bytes = [UInt8](repeating: 0, count: 16384)
        let count = stream.read(&bytes, maxLength: bytes.count)
        stream.close()
        let body = try! JSONSerialization.jsonObject(with: Data(bytes.prefix(count))) as! [String: Any]
        let text = body["input"] as! String
        Self.sent.append(text)
        Self.body = body
        let response = HTTPURLResponse(
            url: url, statusCode: Self.httpStatus, httpVersion: nil,
            headerFields: ["Content-Type": Self.mime])!
        if Self.httpStatus == 302 {
            let next = URLRequest(url: URL(string: "https://other.invalid/speech")!)
            client!.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        }
        client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if Self.httpStatus == 200 {
            let byte: UInt8 = text == "first" ? 1 : 2
            client!.urlProtocol(self, didLoad: Data(repeating: byte, count: 4097))
            client!.urlProtocol(self, didLoad: Data([byte, byte, byte]))
            if text == "first" && Self.skipFinish { return }
        } else {
            client!.urlProtocol(self, didLoad: Data("fake-secret private reply".utf8))
        }
        client!.urlProtocolDidFinishLoading(self)
    }

    static func transport(_ request: SpeechRequest) -> Transport {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Fixture.self]
        return Transport(request, key: "fake-secret", config: config)
    }
}

@main
enum CloudTests {
    static func mustFail(_ block: () throws -> Void) {
        do {
            try block()
            preconditionFailure("accepted invalid input")
        } catch {}
    }

    static func credentials() throws {
        for provider in Provider.allCases {
            var reads = 0
            func read(_ value: String?, installed: Bool = false) throws -> String {
                let env = value.map { [provider.variable: $0] } ?? [:]
                return try Credential.read(provider, standalone: !installed, environment: env) { requested in
                    precondition(requested == provider)
                    reads += 1
                    return "stored"
                }
            }
            let direct = try read("provided")
            for malformed in ["", "not valid", "test\n", String(repeating: "x", count: 4097)] {
                mustFail { _ = try read(malformed) }
            }
            precondition(direct == "provided" && reads == 0)
            let saved = try read(nil)
            let installed = try read("ignored", installed: true)
            precondition(saved == "stored" && installed == "stored" && reads == 2)
        }
    }

    static func profiles() throws {
        let hf = try SpeechProfile(provider: .hf, model: "Org/custom-tts:provider")
        let req = try hf.selection(model: nil, voice: nil, format: nil)
        let request = try req.request(key: "fake-key", text: "A test.")
        precondition(request.url?.absoluteString == "https://router.huggingface.co/v1/audio/speech")
        let object = try JSONDecoder().decode([String: String].self, from: request.httpBody!)
        precondition(object == ["model": "Org/custom-tts:provider", "input": "A test."])
        let router = try SpeechProfile(
            provider: .openrouter, model: "provider/tts:free",
            voices: ["en-US-Harper:voice"], format: "wav")
        let selected = try router.selection(model: "tts-free", voice: "voice-1", format: "wav")
        precondition(selected.voice == "en-US-Harper:voice" && selected.model == "provider/tts:free")
        mustFail { _ = try router.selection(model: nil, voice: "other", format: "wav") }
        mustFail { _ = try SpeechProfile(provider: .openai, model: "bad-model") }
        mustFail { _ = try SpeechProfile(provider: .hf, id: "../../other") }
        mustFail { _ = try SpeechProfile(provider: .hf, model: "https://example.invalid") }
        mustFail { _ = try req.request(key: "fake\nsecret", text: "test") }
        let hfCatalog =
            #"[{"id":"test/first","inferenceProviderMapping":[{"provider":"one","task":"text-to-speech","status":"live"}]},{"id":"test/second","inferenceProviderMapping":[{"provider":"two","task":"text-to-speech","status":"offline"}]}]"#
        let hfModels = try Catalog.decode(Data(hfCatalog.utf8), provider: .hf)
        precondition(hfModels.map(\.id) == ["test/first"])
        let orCatalog =
            #"{"data":[{"id":"provider/tts","output_modalities":[{"type":"speech","supported_parameters":{"voice":{"values":["alice"]},"response_format":{"values":["wav"]}}}]}]}"#
        let models = try Catalog.decode(Data(orCatalog.utf8), provider: .openrouter)
        precondition(models.count == 1 && models[0].voices == ["alice"] && models[0].formats == ["wav"])
    }

    static func realtime() throws {
        let realtime = try SpeechProfile(provider: .openai).selection(model: nil, voice: "cedar", format: nil)
        let req = try realtime.request(key: "fake-key", text: "hi")
        precondition(req.url?.absoluteString == "wss://api.openai.com/v1/realtime?model=gpt-realtime-2.1-mini")
        precondition(req.httpBody == nil && req.value(forHTTPHeaderField: "Authorization") == "Bearer fake-key")
        let text = "A \"quoted\" line\n多言語"
        let event = try JSONSerialization.jsonObject(with: Data(realtime.event(text: text).utf8)) as! [String: Any]
        let response = event["response"] as! [String: Any]
        let items = response["input"] as! [[String: Any]]
        let content = items[0]["content"] as! [[String: String]]
        let output = (response["audio"] as! [String: Any])["output"] as! [String: Any]
        precondition(output["voice"] as? String == "cedar")
        precondition(event["type"] as? String == "response.create" && response["conversation"] as? String == "none")
        precondition(content == [["type": "input_text", "text": text]])
        let delta = try SpeechRequest.Frame.decode(
            Data(#"{"type":"response.output_audio.delta","delta":"AQIDBA=="}"#.utf8))
        precondition(delta == .audio(Data([1, 2, 3, 4])))
        let done = try SpeechRequest.Frame.decode(
            Data(#"{"type":"response.done","response":{"status":"completed"}}"#.utf8))
        precondition(done == .done)
        for frame in [
            #"{"type":"response.output_audio.delta","delta":"!"}"#,
            #"{"type":"error","message":"private"}"#,
            #"{"type":"response.done","response":{"status":"cancelled"}}"#,
        ] {
            mustFail { _ = try SpeechRequest.Frame.decode(Data(frame.utf8)) }
        }
    }

    @MainActor static func http() async throws {
        for provider in [Provider.hf, .openrouter] {
            let request = try SpeechProfile(provider: provider).selection(model: nil, voice: nil, format: nil)
            let transport = Fixture.transport(request)
            for (status, mime) in [
                (200, "audio/mpeg"), (403, "text/plain"), (200, "application/json"), (302, "audio/wav"),
            ] {
                Fixture.httpStatus = status
                Fixture.mime = mime
                var data = Data()
                let failure: CloudError? = try await withCheckedThrowingContinuation { continuation in
                    do {
                        try transport.start("private reply", audio: { data.append($0) }) {
                            continuation.resume(returning: $0)
                        }
                    } catch { continuation.resume(throwing: error) }
                }
                precondition(Fixture.body["voice"] as? String == provider.defaultVoices[0])
                precondition(Fixture.body["model"] as? String == provider.defaultModels[0])
                if status == 200 && mime == "audio/mpeg" {
                    precondition(failure == nil && data.count == 4100)
                } else {
                    precondition(data.isEmpty && failure != nil)
                    precondition(
                        !failure!.localizedDescription.contains("secret")
                            && !failure!.localizedDescription.contains("private"))
                }
            }
        }
    }

    @MainActor static func playback(bargeIn: Bool) async throws {
        Fixture.httpStatus = 200
        Fixture.mime = "audio/pcm"
        Fixture.sent = []
        Fixture.skipFinish = bargeIn
        PCMPlayer.stopped = 0
        PCMPlayer.samples = []
        let speech = try SpeechProfile(provider: .openai).selection(model: "gpt-4o-mini-tts", voice: nil, format: nil)
        var stream: CloudStream!
        let result: Int = try await withCheckedThrowingContinuation { completion in
            stream = CloudStream(request: speech, transport: Fixture.transport(speech), stream: true, bargeIn: bargeIn)
            {
                completion.resume(with: $0)
            }
            PCMPlayer.onFirst = {
                stream.accept(#"{"type":"request_started","source":"typed","id":"q2"}"#)
                if bargeIn { precondition(PCMPlayer.stopped == 1) }
                stream.accept(#"{"type":"assistant_delta","id":"c","text":"Third. "}"#)
                stream.accept(#"{"type":"assistant_response","id":"c","text":"Third. Last."}"#)
                stream.accept(#"{"type":"assistant_response","id":"c","text":"Third. Last."}"#)
                stream.finish()
            }
            stream.accept(#"{"type":"assistant_response","id":"a","text":"first"}"#)
            stream.accept(#"{"type":"assistant_response","id":"b","text":"queued"}"#)
        }
        let expected = bargeIn ? ["first", "Third.", "Last."] : ["first", "queued", "Third.", "Last."]
        precondition(result == expected.count && Fixture.sent == expected)
        precondition(PCMPlayer.samples.allSatisfy { $0.count.isMultiple(of: 2) })
        // URLSession is allowed to coalesce or split the two fixture writes.
        let bytes = Data(PCMPlayer.samples.joined())
        let tail = Data(repeating: 2, count: (expected.count - 1) * 4100)
        precondition(bytes.suffix(tail.count) == tail)
        precondition(bytes.dropLast(tail.count).allSatisfy { $0 == 1 })
    }

    @MainActor static func socketPlayback() async throws {
        PCMPlayer.samples = []
        PCMPlayer.stopped = 0
        let request = try SpeechProfile(provider: .openai).selection(model: nil, voice: nil, format: nil)
        var sockets = [FakeSocket]()
        let transport = Transport(request, key: "fake-secret") { request in
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer fake-secret")
            precondition(request.url?.scheme == "wss" && request.url?.host == "api.openai.com")
            let socket = FakeSocket()
            sockets.append(socket)
            return socket
        }
        var stream: CloudStream!
        let count: Int = try await withCheckedThrowingContinuation { completion in
            stream = CloudStream(request: request, transport: transport, stream: false, bargeIn: true) {
                completion.resume(with: $0)
            }
            PCMPlayer.onFirst = {
                stream.accept(#"{"type":"request_started","source":"spoken_summary","id":"q2"}"#)
                precondition(PCMPlayer.stopped == 1 && sockets[0].state == .completed)
                stream.accept(#"{"type":"assistant_response","id":"c","text":"replacement"}"#)
                stream.accept(#"{"type":"assistant_response","id":"d","text":"next"}"#)
                stream.finish()
            }
            stream.accept(#"{"type":"assistant_response","id":"a","text":"first"}"#)
            stream.accept(#"{"type":"assistant_response","id":"b","text":"queued"}"#)
        }
        precondition(count == 3 && sockets.map(\.inputs) == [["first"], ["replacement", "next"]])
        precondition(sockets.allSatisfy { $0.state == .completed })
        precondition(PCMPlayer.samples.map { $0.first! } == [1, 1, 2])
    }

    static func main() async throws {
        alarm(15)
        try credentials()
        try profiles()
        try realtime()
        try await http()
        try await playback(bargeIn: true)
        try await playback(bargeIn: false)
        try await socketPlayback()
        print("Cloud request, catalog, Realtime frame, cancellation, queue and mock network tests passed.")
    }
}
