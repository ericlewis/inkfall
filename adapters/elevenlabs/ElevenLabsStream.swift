import Foundation

struct SpeechError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

// All input, URLSession callbacks and playback completions run on the main queue.
// active stays set until the last buffer plays, even after HTTP finishes.
final class ElevenLabsStream: NSObject, URLSessionDataDelegate,
    @unchecked Sendable
{
    private let endpoint: URL
    private let key: String?
    private let bargeIn: Bool
    private let configuration: URLSessionConfiguration
    private let makePlayer: () throws -> any AudioOutput
    private let completion: (Result<Int, SpeechError>) -> Void
    private lazy var session = URLSession(
        configuration: configuration,
        delegate: self,
        delegateQueue: .main
    )
    private var seen = Set<String>()
    private var pending = [URLRequest]()
    private var active: URLSessionDataTask?
    private var player: (any AudioOutput)?
    private var receivedAudio = false
    private var remainder = Data()
    private var closed = false

    init(
        voice: String,
        key: String?,
        bargeIn: Bool = true,
        configuration: URLSessionConfiguration = .ephemeral,
        makePlayer: @escaping () throws -> any AudioOutput = { try PCMPlayer() },
        completion: @escaping (Result<Int, SpeechError>) -> Void
    ) {
        self.endpoint = URL(
            string:
                "https://api.elevenlabs.io/v1/text-to-speech/\(voice)/stream?output_format=pcm_24000"
        )!
        self.key = key
        self.bargeIn = bargeIn
        self.makePlayer = makePlayer
        self.completion = completion
        self.configuration = configuration
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 300
        configuration.urlCache = nil
    }

    func accept(_ line: String) {
        guard
            let event = try? JSONSerialization.jsonObject(with: Data(line.utf8))
                as? [String: Any],
            let id = event["id"] as? String, !id.isEmpty
        else { return }
        if event["type"] as? String == "request_started" {
            if bargeIn, let source = event["source"] as? String,
                ["typed", "spoken_summary"].contains(source)
            {
                pending.removeAll()
                active?.cancel()
                active = nil
                player = nil
                remainder.removeAll()
            }
            return
        }
        guard event["type"] as? String == "assistant_response",
            let text = event["text"] as? String,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            seen.insert(id).inserted
        else { return }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode([
            "text": text, "model_id": "eleven_flash_v2_5",
        ])
        guard request.httpBody != nil else {
            return fail("Unable to encode speech request.")
        }
        guard let key else { return }  // Dry run. No connection or audio device.
        request.setValue(key, forHTTPHeaderField: "xi-api-key")
        guard pending.count < 128 else { return fail("Speech queue full.") }
        pending.append(request)
        playNext()
    }

    func finish() {
        closed = true
        playNext()
    }

    private func playNext() {
        guard active == nil else { return }
        guard !pending.isEmpty else {
            if closed { completion(.success(seen.count)) }
            return
        }
        let task = session.dataTask(with: pending.removeFirst())
        receivedAudio = false
        active = task
        task.resume()
    }

    private func fail(_ message: String) {
        active?.cancel()
        active = nil
        player = nil
        completion(.failure(SpeechError(message)))
    }

    // Never forward a private header or the body to another origin.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard dataTask === active else { return completionHandler(.cancel) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            completionHandler(.cancel)
            return fail("Speech request failed (HTTP \(status)).")
        }
        let mime = response.mimeType ?? ""
        guard
            ["audio/pcm", "audio/x-pcm", "application/octet-stream"].contains(
                mime
            )
        else {
            completionHandler(.cancel)
            return fail("Expected PCM audio.")
        }
        completionHandler(.allow)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive data: Data
    ) {
        guard dataTask === active else { return }
        // HTTP chunk boundaries can split a 16-bit PCM sample.
        remainder.append(data)
        let count = remainder.count & ~1
        guard count > 0 else { return }
        do {
            if player == nil { player = try makePlayer() }
            try player?.append(pcm: remainder.prefix(count))
            receivedAudio = true
            remainder = Data(remainder.dropFirst(count))
        } catch {
            fail("Could not play PCM audio.")
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard task === active else { return }
        guard error == nil else {
            return fail("Speech request failed. Check your connection.")
        }
        guard receivedAudio, let player, remainder.isEmpty else {
            return fail("Empty or incomplete PCM audio.")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 300) {
            [weak self, weak task] in
            guard let self, let task, self.active === task else { return }
            self.fail("Audio playback timed out.")
        }
        player.whenPlayed { [weak self] in
            guard let self, self.active === task else { return }
            self.active = nil
            self.playNext()
        }
    }
}
