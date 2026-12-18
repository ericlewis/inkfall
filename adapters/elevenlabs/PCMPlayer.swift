import AVFoundation
import Foundation

#if SWIFT_PACKAGE
    import InkfallCore
#endif

private enum PCMError: Error {
    case invalidAudio
}

protocol AudioOutput: AnyObject, Sendable {
    func append(pcm: Data) throws
    func whenPlayed(_ completion: @escaping @Sendable () -> Void)
}

protocol PCMBackend: AnyObject, Sendable {
    var isRunning: Bool { get }
    var isPlaying: Bool { get }
    func start() throws
    func play() throws
    func stop()
    func schedule(_ buffer: AVAudioPCMBuffer, completion: @escaping @Sendable () -> Void)
}

private final class AVAudioPCMBackend: PCMBackend, @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()

    init(format: AVAudioFormat) throws {
        engine.attach(node)
        if #available(macOS 27.0, *) {
            try engine.connectNode(node, to: engine.mainMixerNode, format: format)
        } else {
            engine.connect(node, to: engine.mainMixerNode, format: format)
        }
    }

    var isRunning: Bool { engine.isRunning }
    var isPlaying: Bool { node.isPlaying }

    func start() throws {
        try engine.start()
    }

    func play() throws {
        if #available(macOS 27.0, *) {
            try node.playAudio()
        } else {
            node.play()
        }
    }

    func stop() {
        node.stop()
        engine.stop()
    }

    func schedule(_ buffer: AVAudioPCMBuffer, completion: @escaping @Sendable () -> Void) {
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in
            completion()
        }
    }
}

// ElevenLabs pcm_24000 is mono signed 16-bit little-endian audio.
final class PCMPlayer: AudioOutput, @unchecked Sendable {
    private let backend: any PCMBackend
    private let playbackSignal: @Sendable (Bool) -> Void
    private let format: AVAudioFormat
    private let pending = DispatchGroup()
    private var queuedBuffers = 0

    init(
        backend: (any PCMBackend)? = nil,
        playbackSignal: @escaping @Sendable (Bool) -> Void = { PlaybackSignal.set($0) }
    ) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1) else {
            throw PCMError.invalidAudio
        }
        self.format = format
        self.backend = try backend ?? AVAudioPCMBackend(format: format)
        self.playbackSignal = playbackSignal
    }

    func append(pcm: Data) throws {
        guard !pcm.isEmpty, pcm.count.isMultiple(of: 2), pcm.count / 2 <= Int(UInt32.max),
            let buffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(pcm.count / 2)
            ), let channel = buffer.floatChannelData?.pointee
        else {
            throw PCMError.invalidAudio
        }
        let frames = pcm.count / 2
        pcm.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for index in 0..<frames {
                let bits = UInt16(bytes[index * 2]) | (UInt16(bytes[index * 2 + 1]) << 8)
                channel[index] = Float(Int16(bitPattern: bits)) / 32_768
            }
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        if queuedBuffers == 0 {
            if !backend.isRunning { try backend.start() }
            if !backend.isPlaying { try backend.play() }
            playbackSignal(true)
        }
        let completion = pending
        completion.enter()
        queuedBuffers += 1
        backend.schedule(buffer) { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.queuedBuffers -= 1
                if self.queuedBuffers == 0 { self.playbackSignal(false) }
            }
            completion.leave()
        }
    }

    func whenPlayed(_ completion: @escaping @Sendable () -> Void) {
        pending.notify(queue: .main, execute: completion)
    }

    deinit {
        if queuedBuffers > 0 { playbackSignal(false) }
        backend.stop()
    }
}
