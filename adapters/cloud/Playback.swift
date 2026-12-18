import AVFoundation
import Foundation

// Keep the shared PCM player for raw 24 kHz frames. AVAudioPlayer decodes
// container formats in memory, using the sample rate returned by the provider.
final class Playback: NSObject, AVAudioPlayerDelegate {
    private let mode: SpeechRequest.Audio
    private var pending = Data()
    private var pcm: PCMPlayer?
    private var file: AVAudioPlayer?
    private var completion: ((Bool) -> Void)?

    init(_ mode: SpeechRequest.Audio) { self.mode = mode }

    func stop() {
        completion = nil
        file?.stop()
        file = nil
        pcm = nil
        pending.removeAll()
    }

    func append(_ data: Data) throws {
        pending.append(data)
        if mode == .pcm && pending.count >= 4096 { try flush() }
    }

    private func flush() throws {
        let length = pending.count & ~1
        guard length > 0 else { return }
        if pcm == nil {
            guard !["RIFF","OggS","fLaC","ID3"].contains(where: { pending.starts(with: $0.utf8) }) else {
                throw CloudError("Expected raw PCM. Check the model’s audio format.")
            }
            pcm = try PCMPlayer()
        }
        try pcm?.append(pcm: pending.prefix(length))
        pending = Data(pending.dropFirst(length))
    }

    func drain(_ done: @escaping (Bool) -> Void) throws {
        switch mode {
        case .pcm:
            try flush()
            guard let pcm, pending.isEmpty else { throw CloudError("Truncated PCM audio.") }
            pcm.whenPlayed { done(true) }
        case .file:
            let player = try AVAudioPlayer(data: pending)
            pending.removeAll()
            player.delegate = self
            file = player
            completion = done
            guard player.play() else { throw CloudError("Could not play the returned audio.") }
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        if player === file { completion?(flag) }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        if player === file { completion?(false) }
    }
}

// All access (including the stdin handoff) is confined to the main queue.
@MainActor final class CloudStream {
    private let request: SpeechRequest
    private let transport: Transport?
    private let playback: Playback
    private var queue: SpeechQueue
    private var active = false
    private var closed = false
    private var finished = false
    private var generation = 0
    private var count = 0
    private let completion: (Result<Int, CloudError>) -> Void

    init(request: SpeechRequest, transport: Transport?, stream: Bool, bargeIn: Bool,
         completion: @escaping (Result<Int, CloudError>) -> Void) {
        self.request = request
        self.transport = transport
        self.completion = completion
        playback = Playback(request.audio)
        queue = SpeechQueue(stream: stream, bargeIn: bargeIn)
    }

    func accept(_ line: String) {
        guard !closed && !finished else { return }
        if queue.accept(line) { stop() }
        if queue.droppedFinals > 0 { return fail(CloudError("Speech queue full.")) }
        playNext()
    }

    func finish() {
        closed = true
        playNext()
    }

    private func stop() {
        generation &+= 1
        transport?.cancel()
        playback.stop()
        active = false
    }

    private func fail(_ error: Error) {
        guard !finished else { return }
        finished = true
        stop()
        completion(.failure(error as? CloudError ?? CloudError("Could not process speech audio.")))
    }

    private func playNext() {
        guard !active, !finished else { return }
        while let text = queue.next() {
            guard text.utf8.count <= 65_536 else { return fail(CloudError("Input exceeds 64 KiB.")) }
            count += 1
            do {
                guard let transport else {
                    _ = try request.request(key: "dry-run", text: text)
                    if request.realtime { _ = try request.event(text: text) }
                    continue
                }
                active = true
                generation &+= 1
                let turn = generation
                try transport.start(text) { [weak self] data in
                    guard let self, self.generation == turn else { return }
                    do { try self.playback.append(data) }
                    catch { self.fail(error) }
                } end: { [weak self] error in
                    guard let self, self.generation == turn else { return }
                    if let error { return self.fail(error) }
                    do {
                        try self.playback.drain { [weak self] ok in
                            guard let self, self.generation == turn else { return }
                            guard ok else { return self.fail(CloudError("Audio playback failed.")) }
                            self.active = false
                            self.playback.stop()
                            self.playNext()
                        }
                    } catch { self.fail(error) }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 600) { [weak self] in
                    if let self, self.generation == turn && self.active { self.fail(CloudError("Playback timed out.")) }
                }
                return
            } catch { return fail(error) }
        }
        if closed {
            finished = true
            transport?.cancel()
            completion(.success(count))
        }
    }
}
