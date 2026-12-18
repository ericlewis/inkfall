import AVFoundation

// Shadow only the output devices. Exercise the real PCM conversion,
// startup, completion and playback events without opening an audio route.
enum PlaybackSignal {
    static var events = [Bool]()
    static func set(_ active: Bool) { events.append(active) }
}

final class AVAudioEngine {
    struct StartFailed: Error {}
    static var attempts = 0
    var isRunning = false
    let mainMixerNode = 0
    func attach(_ node: AVAudioPlayerNode) {}
    func connect(_ node: AVAudioPlayerNode, to: Int, format: AVAudioFormat) {}
    func connectNode(_ node: AVAudioPlayerNode, to: Int, format: AVAudioFormat) throws {}
    func start() throws {
        Self.attempts += 1
        if Self.attempts == 1 { throw StartFailed() }
        isRunning = true
    }
    func stop() { isRunning = false }
}

final class AVAudioPlayerNode {
    enum Completion { case dataPlayedBack }
    static var completions = [(Completion) -> Void]()
    var isPlaying = false
    func play() { isPlaying = true }
    func playAudio() throws { play() }
    func stop() { isPlaying = false }
    func scheduleBuffer(_ buffer: AVAudioPCMBuffer, completionCallbackType: Completion,
                        completion: @escaping (Completion) -> Void) {
        precondition(isPlaying && buffer.frameLength == 1)
        Self.completions.append(completion)
    }
}

@main
enum PCMPlayerTests {
    static func main() throws {
        var player: PCMPlayer? = try PCMPlayer()
        let sample = Data([0, 0])
        precondition(AVAudioEngine.attempts == 0)
        do { try player!.append(pcm: sample); fatalError("expected failed startup") }
        catch is AVAudioEngine.StartFailed {}
        precondition(PlaybackSignal.events.isEmpty && AVAudioPlayerNode.completions.isEmpty)
        try player!.append(pcm: sample)
        try player!.append(pcm: sample)
        precondition(PlaybackSignal.events == [true])
        AVAudioPlayerNode.completions.removeFirst()(.dataPlayedBack)
        DispatchQueue.main.async {
            precondition(PlaybackSignal.events == [true])
            AVAudioPlayerNode.completions.removeFirst()(.dataPlayedBack)
        }
        player!.whenPlayed {
            precondition(PlaybackSignal.events == [true, false])
            try! player!.append(pcm: sample)
            precondition(AVAudioEngine.attempts == 2 && PlaybackSignal.events == [true, false, true])
            player = nil
            precondition(PlaybackSignal.events == [true, false, true, false])
            print("PCM lifecycle tests passed")
            exit(0)
        }
        alarm(5)
        dispatchMain()
    }
}
