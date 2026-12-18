import Foundation

protocol SpeechSocket: AnyObject, Sendable {
    var state: URLSessionTask.State { get }
    func resume()
    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?)
    func send(_ message: URLSessionWebSocketTask.Message, completionHandler: @escaping @Sendable (Error?) -> Void)
    func receive(completionHandler: @escaping @Sendable (Result<URLSessionWebSocketTask.Message, Error>) -> Void)
}

extension URLSessionWebSocketTask: SpeechSocket {}

// All callbacks and queue mutations are serialized on the main queue. After
// cancellation no callback from the old request can reach the next player.
final class Transport: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let config: URLSessionConfiguration
    private lazy var session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
    private let request: SpeechRequest
    private let key: String
    private var active: URLSessionDataTask?
    private let openSocket: ((URLRequest) -> SpeechSocket)?
    private var socket: SpeechSocket?
    private var generation = 0
    private var received = 0
    private var onAudio: ((Data) -> Void)?
    private var onEnd: ((CloudError?) -> Void)?
    private let limit = 24 * 1024 * 1024

    init(
        _ request: SpeechRequest, key: String, config: URLSessionConfiguration = .ephemeral,
        openSocket: ((URLRequest) -> SpeechSocket)? = nil
    ) {
        self.request = request
        self.key = key
        self.config = config
        self.openSocket = openSocket
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
    }

    func cancel() {
        generation &+= 1
        onAudio = nil
        onEnd = nil
        active?.cancel()
        active = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }

    func start(
        _ text: String, audio: @escaping (Data) -> Void,
        end: @escaping (CloudError?) -> Void
    ) throws {
        let prepared = try request.request(key: key, text: text)
        received = 0
        onAudio = audio
        onEnd = end
        generation &+= 1
        let current = generation
        if request.realtime {
            let message = try request.event(text: text)
            if socket?.state != .running {
                socket = openSocket?(prepared) ?? session.webSocketTask(with: prepared)
                socket?.resume()
            }
            guard let socket else { throw CloudError("Could not open Realtime connection.") }
            socket.send(.string(message)) { [weak self, weak socket] error in
                DispatchQueue.main.async {
                    guard let self, let socket, self.generation == current, self.socket === socket else { return }
                    guard error == nil else { return self.complete(CloudError("Could not send Realtime request.")) }
                    self.receive(socket, current)
                }
            }
        } else {
            active = session.dataTask(with: prepared)
            active?.resume()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in
            guard let self, self.generation == current, self.onEnd != nil else { return }
            self.complete(CloudError("Speech request timed out."))
        }
    }

    private func receive(_ socket: SpeechSocket, _ current: Int) {
        socket.receive { [weak self, weak socket] result in
            DispatchQueue.main.async {
                guard let self, let socket, self.socket === socket, self.generation == current else { return }
                do {
                    let data: Data
                    switch try result.get() {
                    case .string(let value): data = Data(value.utf8)
                    case .data(let value): data = value
                    @unknown default: throw CloudError("Unknown Realtime frame.")
                    }
                    switch try SpeechRequest.Frame.decode(data) {
                    case .audio(let pcm): self.deliver(pcm)
                    case .done: return self.complete(nil)
                    case .other: break
                    }
                    if self.onEnd != nil { self.receive(socket, current) }
                } catch {
                    self.complete(
                        error as? CloudError ?? CloudError("Realtime connection closed. Check credentials and network.")
                    )
                }
            }
        }
    }

    private func deliver(_ data: Data) {
        received += data.count
        guard received <= limit else { return complete(CloudError("Speech response too large.")) }
        onAudio?(data)
    }

    private func complete(_ failure: CloudError?) {
        let callback = onEnd
        onAudio = nil
        onEnd = nil
        let error = failure ?? (received == 0 ? CloudError("Empty speech response.") : nil)
        if error != nil { cancel() }
        active = nil
        callback?(error)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard dataTask === active else { return completionHandler(.cancel) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let mime = response.mimeType ?? ""
        let pcm = ["audio/pcm", "audio/x-pcm"].contains(mime)
        let compatible = request.audio == .pcm ? pcm : (mime.hasPrefix("audio/") && !pcm && mime != "audio/l16")
        guard status == 200, response.expectedContentLength <= limit,
            compatible || mime == "application/octet-stream"
        else {
            completionHandler(.cancel)
            return complete(
                CloudError(
                    status != 200
                        ? "Speech failed (HTTP \(status)). Check credentials, access, model and voice."
                        : "Unsupported audio response. Check the model’s output format."))
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if dataTask === active { deliver(data) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if task === active { complete(error == nil ? nil : CloudError("Speech transfer failed.")) }
    }
}
