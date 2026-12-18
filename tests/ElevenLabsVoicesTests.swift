import Foundation

// Every request, including an accidental redirect, stays inside this process.
private final class VoiceEndpoint: URLProtocol {
    enum Reply {
        case json(String, token: String? = nil)
        case status(Int)
        case redirect
        case failure
        case wait(AsyncStream<Bool>.Continuation)
    }

    static var replies: [Reply] = []
    private var waiting: AsyncStream<Bool>.Continuation?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        precondition(url.scheme == "https" && url.host == "api.elevenlabs.io" && url.path == "/v2/voices")
        precondition(request.httpMethod == "GET" && request.httpBody == nil && request.httpBodyStream == nil)
        precondition(request.value(forHTTPHeaderField: "xi-api-key") == "fake-key")
        precondition(request.value(forHTTPHeaderField: "Cookie") == nil && !url.absoluteString.contains("fake-key"))
        precondition(!Self.replies.isEmpty)
        let reply = Self.replies.removeFirst()
        var expected = ["page_size": "100", "include_total_count": "false"]
        if case let .json(_, token?) = reply { expected["next_page_token"] = token }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        precondition(items.count == expected.count && items.allSatisfy { expected[$0.name] == $0.value })
        precondition(!url.absoluteString.contains("+"))

        let code: Int, body: String
        switch reply {
        case let .json(json, _): code = 200; body = json
        case let .status(status): code = status; body = "server-private fake-key"
        case .redirect:
            let next = URL(string: "https://other.invalid/voices")!
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil,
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
        case let .wait(continuation):
            waiting = continuation
            continuation.yield(true)
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil,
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

@main
struct ElevenLabsVoicesTests {
    private static func load(_ replies: [VoiceEndpoint.Reply], key: String = "fake-key") async throws -> [ElevenLabsVoice] {
        VoiceEndpoint.replies = replies
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [VoiceEndpoint.self]
        defer {
            precondition(VoiceEndpoint.replies.isEmpty)
            if !replies.isEmpty {
                precondition(config.urlCache == nil && config.urlCredentialStorage == nil)
                precondition(config.httpCookieStorage == nil && !config.httpShouldSetCookies)
            }
        }
        return try await ElevenLabsVoices.fetch(key: key, configuration: config)
    }

    private static func rejected(_ replies: [VoiceEndpoint.Reply], _ reason: String, key: String = "fake-key") async {
        do {
            _ = try await load(replies, key: key)
            preconditionFailure("Expected a voice lookup error")
        } catch {
            let message = error.localizedDescription
            precondition(message.contains(reason), message)
            precondition(!message.contains("server-private") && !message.contains("fake-key"))
        }
    }

    static func main() async throws {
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
        precondition(voices == [
            ElevenLabsVoice(id: "demo-01", name: "Côte d’Azur", category: "premade", labels: ["language": "French"]),
            ElevenLabsVoice(id: "Other", name: "Other", category: nil, labels: [:]),
        ])
        for query in ["", "  ", "DEMO", "cote", "AZUR french", "language", "preMade"] {
            precondition(voices[0].matches(query))
        }
        precondition(!voices[0].matches("French italian"))
        let empty = try await load([.json(#"{"voices":[],"has_more":false}"#)])
        precondition(empty.isEmpty)
        let defaults = (0...100).map { #"{"voice_id":"voice-\#($0)"}"# }.joined(separator: ",")
        let expanded = try await load([.json(#"{"voices":[\#(defaults)],"has_more":false}"#)])
        precondition(expanded.count == 101)

        for key in [" ", "fake-key\r\nHost: example", String(repeating: "x", count: 4097)] {
            await rejected([], "API key", key: key)
        }
        for code in [401, 403] { await rejected([.status(code)], "permission to read voices") }
        await rejected([.status(429)], "rate limit")
        await rejected([.status(503)], "manually")
        await rejected([.failure], "connection")
        await rejected([.redirect], "manually")
        for json in ["server-private fake-key", "{}", #"{"voices":[],"has_more":true}"#,
                     #"{"voices":[],"has_more":true,"next_page_token":"fake-key"}"#,
                     #"{"voices":[],"has_more":true,"next_page_token":" "}"#] {
            await rejected([.json(json)], "invalid voice list")
        }
        let cycle = #"{"voices":[],"has_more":true,"next_page_token":"repeat"}"#
        await rejected([.json(cycle), .json(cycle, token: "repeat")], "invalid voice list")
        await rejected((0..<100).map { index in
            .json(#"{"voices":[],"has_more":true,"next_page_token":"\#(index+1)"}"#,
                  token: index == 0 ? nil : String(index))
        }, "too large")

        let (events, signal) = AsyncStream<Bool>.makeStream()
        let task = Task { try await load([.wait(signal)]) }
        var iterator = events.makeAsyncIterator()
        let started = await iterator.next()
        precondition(started == true)
        task.cancel()
        do {
            _ = try await task.value
            preconditionFailure("Expected cancellation")
        } catch is CancellationError {}
        let stopped = await iterator.next()
        precondition(stopped == false)
        print("ElevenLabs voice lookup tests passed")
    }
}
