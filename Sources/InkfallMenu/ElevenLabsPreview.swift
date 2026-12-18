import AVFoundation
import Observation

// Previewing a sample never configures the speech service.
@Observable
@MainActor
final class ElevenLabsPreview {
    enum State: Equatable {
        case idle
        case loading(String)
        case playing(String)
        case failed(String)
    }

    typealias Fetch = @Sendable (URL) async throws -> Data
    typealias Play = @MainActor (Data, @escaping @MainActor (Bool) -> Void) throws -> () -> Void

    private(set) var state = State.idle
    private let fetch: Fetch
    private let play: Play
    @ObservationIgnored private var download: Task<Void, Never>?
    @ObservationIgnored private var stopAudio: (() -> Void)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var replyPlaying = false

    init(
        fetch: @escaping Fetch = { try await ElevenLabsVoices.sample(at: $0) },
        play: @escaping Play = SamplePlayer.start
    ) {
        self.fetch = fetch
        self.play = play
    }

    var activeID: String? {
        switch state {
        case .loading(let id), .playing(let id): return id
        default: return nil
        }
    }

    func setReplyPlaying(_ playing: Bool) {
        replyPlaying = playing
        if playing { stop() }
    }

    func toggle(_ voice: ElevenLabsVoice) {
        guard !replyPlaying, let url = voice.previewURL else { return }
        let wasActive = activeID == voice.id
        stop()
        guard !wasActive else { return }
        state = .loading(voice.id)
        let current = generation
        download = Task { [weak self, fetch] in
            do {
                let audio = try await fetch(url)
                guard let self, current == self.generation else { return }
                self.download = nil
                self.state = .playing(voice.id)
                let stop = try self.play(audio) { [weak self] success in
                    guard let self, current == self.generation else { return }
                    self.stopAudio = nil
                    self.state = success ? .idle : .failed(voice.id)
                }
                if current == self.generation, self.state == .playing(voice.id) {
                    self.stopAudio = stop
                } else {
                    stop()
                }
            } catch {
                guard let self, current == self.generation else { return }
                self.download = nil
                self.state = .failed(voice.id)
            }
        }
    }

    func stop() {
        generation &+= 1
        download?.cancel()
        download = nil
        stopAudio?()
        stopAudio = nil
        state = .idle
    }
}

private final class SamplePlayer: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
    private let player: AVAudioPlayer
    private let completion: @MainActor (Bool) -> Void

    @MainActor
    private init(data: Data, completion: @escaping @MainActor (Bool) -> Void) throws {
        self.player = try AVAudioPlayer(data: data)
        self.completion = completion
        super.init()
        player.delegate = self
    }

    @MainActor
    static func start(_ data: Data, completion: @escaping @MainActor (Bool) -> Void) throws -> () -> Void {
        let clip = try SamplePlayer(data: data, completion: completion)
        guard clip.player.play() else { throw CocoaError(.fileReadCorruptFile) }
        // AVAudioPlayer keeps a weak delegate. Keep it alive through playback.
        return {
            clip.player.delegate = nil
            clip.player.stop()
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.completion(flag) } }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.completion(false) } }
    }
}
