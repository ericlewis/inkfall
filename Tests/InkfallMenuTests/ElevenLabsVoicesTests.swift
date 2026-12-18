import Foundation
import Testing

@testable import InkfallMenuKit

private let preview = URL(
    string: "https://storage.googleapis.com/eleven-public-prod/premade/voice.mp3?tag=server-private")!
private let cdn = URL(string: "https://cdn.elevenlabs.io/voices/voice.mp3")!

// Every request, including an accidental redirect, stays inside this process.
private final class VoiceEndpoint: URLProtocol, @unchecked Sendable {
    enum Reply: Sendable {
        case json(String, token: String? = nil)
        case audio(Data, type: String = "audio/mpeg", length: Int? = nil)
        case status(Int)
        case redirect
        case failure
        case wait(AsyncStream<Bool>.Continuation)
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var queue: [Reply] = []
    private var waiting: AsyncStream<Bool>.Continuation?

    static func setReplies(_ replies: [Reply]) {
        lock.withLock { queue = replies }
    }

    static var isEmpty: Bool {
        lock.withLock { queue.isEmpty }
    }

    private static func nextReply() -> Reply {
        lock.withLock {
            precondition(!queue.isEmpty)
            return queue.removeFirst()
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        #expect(request.httpMethod == "GET" && request.httpBody == nil && request.httpBodyStream == nil)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil && !url.absoluteString.contains("fake-key"))
        let reply = Self.nextReply()
        if url == preview || url == cdn {
            #expect(request.value(forHTTPHeaderField: "xi-api-key") == nil)
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        } else {
            #expect(url.scheme == "https" && url.host == "api.elevenlabs.io" && url.path == "/v2/voices")
            #expect(request.value(forHTTPHeaderField: "xi-api-key") == "fake-key")
            var expected = ["page_size": "100", "include_total_count": "false"]
            if case .json(_, let token?) = reply { expected["next_page_token"] = token }
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            #expect(items.count == expected.count && items.allSatisfy { expected[$0.name] == $0.value })
            #expect(!url.absoluteString.contains("+"))
        }

        let code: Int
        let body: String
        switch reply {
        case .audio(let bytes, let type, let length):
            var headers = ["Content-Type": type]
            if let length { headers["Content-Length"] = String(length) }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!
            client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client!.urlProtocol(self, didLoad: bytes)
            client!.urlProtocolDidFinishLoading(self)
            return
        case .json(let json, _):
            code = 200
            body = json
        case .status(let status):
            code = status
            body = "server-private fake-key"
        case .redirect:
            let next = URL(string: "https://other.invalid/voices")!
            let response = HTTPURLResponse(
                url: url, statusCode: 302, httpVersion: nil,
                headerFields: ["Location": next.absoluteString])!
            client!.urlProtocol(self, wasRedirectedTo: URLRequest(url: next), redirectResponse: response)
            // A declined redirect returns the original HTTP response.
            client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client!.urlProtocolDidFinishLoading(self)
            return
        case .failure:
            let error = URLError(.cannotConnectToHost, userInfo: [NSLocalizedDescriptionKey: "server-private fake-key"])
            client!.urlProtocol(self, didFailWithError: error)
            return
        case .wait(let continuation):
            waiting = continuation
            if url == preview {
                let response = HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil,
                    headerFields: ["Content-Type": "audio/mpeg"])!
                client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client!.urlProtocol(self, didLoad: Data([1]))
            }
            continuation.yield(true)
            return
        }
        let response = HTTPURLResponse(
            url: url, statusCode: code, httpVersion: nil,
            headerFields: ["Content-Type": "application/json", "Set-Cookie": "secret=value"])!
        client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .allowed)
        client!.urlProtocol(self, didLoad: Data(body.utf8))
        client!.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        waiting?.yield(false)
        waiting?.finish()
    }
}

@Suite("ElevenLabs Voices", .serialized)
struct ElevenLabsVoicesTests {
    private func load(_ replies: [VoiceEndpoint.Reply], key: String = "fake-key") async throws -> [ElevenLabsVoice] {
        VoiceEndpoint.setReplies(replies)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [VoiceEndpoint.self]
        defer {
            #expect(VoiceEndpoint.isEmpty)
            if !replies.isEmpty {
                #expect(config.urlCache == nil && config.urlCredentialStorage == nil)
                #expect(config.httpCookieStorage == nil && !config.httpShouldSetCookies)
            }
        }
        return try await ElevenLabsVoices.fetch(key: key, configuration: config)
    }

    private func rejected(
        _ replies: [VoiceEndpoint.Reply], _ reason: String, key: String = "fake-key",
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        do {
            _ = try await load(replies, key: key)
            Issue.record("Expected a voice lookup error", sourceLocation: sourceLocation)
        } catch {
            let message = error.localizedDescription
            #expect(message.contains(reason), "\(message)", sourceLocation: sourceLocation)
            #expect(
                !message.contains("server-private") && !message.contains("fake-key"),
                sourceLocation: sourceLocation)
        }
    }

    private func sample(_ replies: [VoiceEndpoint.Reply], at url: URL = preview) async throws -> Data {
        VoiceEndpoint.setReplies(replies)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [VoiceEndpoint.self]
        config.httpAdditionalHeaders = ["xi-api-key": "fake-key", "Authorization": "fake-key", "Cookie": "fake-key"]
        defer { #expect(VoiceEndpoint.isEmpty) }
        return try await ElevenLabsVoices.sample(at: url, configuration: config)
    }

    private func rejectsPreview(
        _ replies: [VoiceEndpoint.Reply], at url: URL = preview,
        reason: String = "preview",
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        do {
            _ = try await sample(replies, at: url)
            Issue.record("Expected preview rejection", sourceLocation: sourceLocation)
        } catch {
            let message = error.localizedDescription
            #expect(
                message.contains(reason) && !message.contains("fake-key") && !message.contains("server-private"),
                sourceLocation: sourceLocation)
        }
    }

    @Test func listAndValidation() async throws {
        let first = #"""
            {"voices":[{"voice_id":"demo-01","name":" Côte d’Azur ","category":"premade","labels":{"language":"French"}},
                       {"voice_id":"-invalid"},{"voice_id":"../invalid"}],
             "has_more":true,"next_page_token":"a/+==&x?","total_count":1}
            """#
        let last = #"""
            {"voices":[{"voice_id":"demo-01","name":"duplicate"},{"voice_id":"Other","name":null,"labels":null}],
             "has_more":false,"next_page_token":null}
            """#
        let voices = try await load([.json(first), .json(last, token: "a/+==&x?")], key: " fake-key\n")
        #expect(
            voices == [
                ElevenLabsVoice(
                    id: "demo-01", name: "Côte d’Azur", category: "premade", labels: ["language": "French"]),
                ElevenLabsVoice(id: "Other", name: "Other", category: nil, labels: [:]),
            ])
        for query in ["", "  ", "DEMO", "cote", "AZUR french", "language", "preMade"] {
            #expect(voices[0].matches(query))
        }
        #expect(!voices[0].matches("French italian"))
        let empty = try await load([.json(#"{"voices":[],"has_more":false}"#)])
        #expect(empty.isEmpty)
        let defaults = (0...100).map { #"{"voice_id":"voice-\#($0)"}"# }.joined(separator: ",")
        let expanded = try await load([.json(#"{"voices":[\#(defaults)],"has_more":false}"#)])
        #expect(expanded.count == 101)

        for key in [" ", "fake-key\r\nHost: example", String(repeating: "x", count: 4097)] {
            await rejected([], "API key", key: key)
        }
        for code in [401, 403] { await rejected([.status(code)], "permission to read voices") }
        await rejected([.status(429)], "rate limit")
        await rejected([.status(503)], "manually")
        await rejected([.failure], "connection")
        await rejected([.redirect], "manually")
        for json in [
            "server-private fake-key", "{}", #"{"voices":[],"has_more":true}"#,
            #"{"voices":[],"has_more":true,"next_page_token":"fake-key"}"#,
            #"{"voices":[],"has_more":true,"next_page_token":" "}"#,
        ] {
            await rejected([.json(json)], "invalid voice list")
        }
        let cycle = #"{"voices":[],"has_more":true,"next_page_token":"repeat"}"#
        await rejected([.json(cycle), .json(cycle, token: "repeat")], "invalid voice list")
        await rejected(
            (0..<100).map { index in
                .json(
                    #"{"voices":[],"has_more":true,"next_page_token":"\#(index + 1)"}"#,
                    token: index == 0 ? nil : String(index))
            }, "too large")
    }

    @Test func previews() async throws {
        let list = #"""
            {"voices":[{"voice_id":"one","preview_url":"\#(preview.absoluteString)"},
                       {"voice_id":"two","preview_url":"\#(cdn.absoluteString)"},
                       {"voice_id":"missing"},{"voice_id":"null","preview_url":null},
                       {"voice_id":"invalid","preview_url":{"url":"broken"}},
                       {"voice_id":"bad","preview_url":"not a URL"},
                       {"voice_id":"untrusted","preview_url":"https://other.invalid/example.mp3"}],
             "has_more":false}
            """#
        let voices = try await load([.json(list)])
        #expect(voices.map(\.previewURL) == [preview, cdn, nil, nil, nil, nil, nil])
        let audio = Data([0x49, 0x44, 0x33, 0x04, 0x00])
        let short = try await sample([.audio(audio)])
        let binary = try await sample([.audio(audio, type: "application/octet-stream")], at: cdn)
        #expect(short == audio && binary == audio)
        for url in [
            "http://elevenlabs.io/file", "https://elevenlabs.io.other.invalid/file",
            "https://evilelevenlabs.io/file", "https://user:pass@elevenlabs.io/file",
            "https://cdn.elevenlabs.io:8080/file", "https://storage.googleapis.com/other/file",
            "https://storage.googleapis.com/eleven-public-prod/%2e%2e%2Fother/file",
        ] {
            await rejectsPreview([], at: URL(string: url)!)
        }
        for reply: VoiceEndpoint.Reply in [
            .redirect, .status(404), .failure, .audio(Data()),
            .audio(audio, type: "text/html"),
        ] {
            await rejectsPreview([reply])
        }
        let over = (4 << 20) + 1
        await rejectsPreview([.audio(audio, length: over)], reason: "too large")
        await rejectsPreview([.audio(Data(count: over))], reason: "too large")
    }

    @Test(arguments: [false, true])
    func cancellation(preview: Bool) async throws {
        let (events, signal) = AsyncStream<Bool>.makeStream()
        let task = Task {
            if preview { _ = try await sample([.wait(signal)]) } else { _ = try await load([.wait(signal)]) }
        }
        var iterator = events.makeAsyncIterator()
        let started = await iterator.next()
        #expect(started == true)
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Expected cancellation")
        } catch is CancellationError {}
        let stopped = await iterator.next()
        #expect(stopped == false)
    }
}
