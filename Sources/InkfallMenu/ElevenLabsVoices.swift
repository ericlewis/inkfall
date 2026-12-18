import Foundation

struct ElevenLabsVoice: Identifiable, Equatable {
    let id: String
    let name: String
    let category: String?
    let labels: [String: String]
    let previewURL: URL?

    init(id: String, name: String, category: String?, labels: [String: String], previewURL: URL? = nil) {
        self.id = id
        self.name = name
        self.category = category
        self.labels = labels
        self.previewURL = previewURL
    }

    func matches(_ query: String) -> Bool {
        let fields = [name, id, category ?? ""] + labels.keys + labels.values
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            fields.contains { $0.localizedStandardContains(String(word)) }
        }
    }
}

enum ElevenLabsVoices {
    private struct Page: Decodable {
        let voices: [Voice]
        let has_more: Bool
        let next_page_token: String?

        struct Voice: Decodable {
            let voice_id: String
            let name: String?
            let category: String?
            let labels: [String: String]?
            let preview_url: Preview?
        }

        // A malformed preview field must not hide an otherwise usable voice.
        struct Preview: Decodable {
            let url: URL?

            init(from decoder: Decoder) {
                let raw = try? decoder.singleValueContainer().decode(String.self)
                url = raw.flatMap { URL(string: $0, encodingInvalidCharacters: false) }.flatMap(allowedPreview)
            }
        }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
        static let invalid = Failure("ElevenLabs returned an invalid voice list. Retry or enter a voice ID manually.")
        static let unavailable = Failure("Couldn’t load the voice preview. Try again or choose another voice.")
        static let tooLarge = Failure("This voice preview is too large to play.")
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private static func makeSession(_ configuration: URLSessionConfiguration) -> URLSession {
        configuration.httpAdditionalHeaders = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
    }

    private static func allowedPreview(_ url: URL) -> URL? {
        let path = url.path(percentEncoded: false)
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased(),
            url.user == nil, url.password == nil, url.port == nil || url.port == 443,
            url.fragment == nil, !path.isEmpty, !path.hasSuffix("/"), !path.contains("%"),
            !path.contains("\\"), !path.split(separator: "/").contains("..")
        else { return nil }
        if host == "storage.googleapis.com" {
            return url.path().hasPrefix("/eleven-public-prod/") ? url : nil
        }
        if host == "eleven-public-prod.storage.googleapis.com" { return url }
        return host.wholeMatch(of: #/(?:[a-z0-9-]+\.)*elevenlabs\.io/#) != nil ? url : nil
    }

    static func sample(at url: URL, configuration: URLSessionConfiguration = .ephemeral) async throws -> Data {
        try Task.checkCancellation()
        guard let url = allowedPreview(url) else { throw Failure.unavailable }
        let session = makeSession(configuration)
        defer { session.invalidateAndCancel() }
        let limit = 4 << 20
        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                http.mimeType?.hasPrefix("audio/") == true || http.mimeType == "application/octet-stream"
            else {
                throw Failure.unavailable
            }
            guard http.expectedContentLength <= limit else { throw Failure.tooLarge }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { throw Failure.tooLarge }
                data.append(byte)
            }
            try Task.checkCancellation()
            guard !data.isEmpty else { throw Failure.unavailable }
            return data
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw error as? Failure ?? Failure.unavailable
        }
    }

    static func fetch(key: String, configuration: URLSessionConfiguration = .ephemeral) async throws
        -> [ElevenLabsVoice]
    {
        try Task.checkCancellation()
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.count <= 4096, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw Failure("Enter a valid ElevenLabs API key.")
        }
        let session = makeSession(configuration)
        defer { session.invalidateAndCancel() }

        var voices = [ElevenLabsVoice]()
        var ids = Set<String>()
        var tokens = Set<String>()
        var token: String?
        // Default voices can make the first page larger than page_size.
        for _ in 0..<100 {
            try Task.checkCancellation()
            var url = URLComponents(
                string: "https://api.elevenlabs.io/v2/voices?page_size=100&include_total_count=false")!
            if let token {
                url.queryItems?.append(URLQueryItem(name: "next_page_token", value: token))
                // An opaque token may contain a literal plus, even in a form-encoded query.
                url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            }
            guard let endpoint = url.url else { throw Failure.invalid }
            var request = URLRequest(url: endpoint)
            request.setValue(key, forHTTPHeaderField: "xi-api-key")
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
                throw Failure("Couldn’t reach ElevenLabs. Check your connection or enter a voice ID manually.")
            }
            try Task.checkCancellation()
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200: break
            case 401, 403:
                throw Failure("Check the API key and its permission to read voices, or enter a voice ID manually.")
            case 429: throw Failure("ElevenLabs rate limit reached. Try again later or enter a voice ID manually.")
            default: throw Failure("Couldn’t load ElevenLabs voices. Retry or enter a voice ID manually.")
            }
            guard data.count <= 8 << 20, let page = try? JSONDecoder().decode(Page.self, from: data) else {
                throw Failure.invalid
            }
            for item in page.voices {
                let id = item.voice_id
                guard id.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_-]{0,127}\z"#, options: .regularExpression) != nil,
                    ids.insert(id).inserted
                else { continue }
                let name = item.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let preview = item.preview_url?.url
                voices.append(
                    ElevenLabsVoice(
                        id: id, name: name.isEmpty ? id : name,
                        category: item.category, labels: item.labels ?? [:],
                        previewURL: preview?.absoluteString.contains(key) == true ? nil : preview))
            }
            try Task.checkCancellation()
            if !page.has_more { return voices }
            guard let next = page.next_page_token, next.utf8.count <= 4096,
                !next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                !next.contains(key), tokens.insert(next).inserted
            else {
                throw Failure.invalid
            }
            token = next
        }
        throw Failure("The ElevenLabs voice list is too large. Enter a voice ID manually.")
    }
}
