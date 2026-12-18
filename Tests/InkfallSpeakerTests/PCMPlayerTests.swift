import AVFoundation
import Testing

@testable import ElevenLabsSpeaker

// Exercise the real PCM conversion, startup, completion and playback events
// without opening an audio route.
private final class FakePCMBackend: PCMBackend, @unchecked Sendable {
    struct StartFailed: Error {}

    var attempts = 0
    var isRunning = false
    var isPlaying = false
    var completions: [@Sendable () -> Void] = []

    func start() throws {
        attempts += 1
        if attempts == 1 { throw StartFailed() }
        isRunning = true
    }

    func play() throws {
        isPlaying = true
    }

    func stop() {
        isPlaying = false
        isRunning = false
    }

    func schedule(_ buffer: AVAudioPCMBuffer, completion: @escaping @Sendable () -> Void) {
        #expect(isPlaying && buffer.frameLength == 1)
        completions.append(completion)
    }
}

private final class SignalRecorder: @unchecked Sendable {
    var events = [Bool]()
}

@Suite("PCM Player")
struct PCMPlayerTests {
    @Test @MainActor func lifecycle() async throws {
        let backend = FakePCMBackend()
        let signals = SignalRecorder()
        var player: PCMPlayer? = try PCMPlayer(backend: backend) { active in
            signals.events.append(active)
        }
        let sample = Data([0, 0])
        #expect(backend.attempts == 0)
        #expect(throws: FakePCMBackend.StartFailed.self) {
            try player!.append(pcm: sample)
        }
        #expect(signals.events.isEmpty && backend.completions.isEmpty)
        try player!.append(pcm: sample)
        try player!.append(pcm: sample)
        #expect(signals.events == [true])
        backend.completions.removeFirst()()
        DispatchQueue.main.async {
            #expect(signals.events == [true])
            backend.completions.removeFirst()()
        }
        await withCheckedContinuation { continuation in
            player!.whenPlayed {
                continuation.resume()
            }
        }
        #expect(signals.events == [true, false])
        try player!.append(pcm: sample)
        #expect(backend.attempts == 2 && signals.events == [true, false, true])
        player = nil
        #expect(signals.events == [true, false, true, false])
    }
}
