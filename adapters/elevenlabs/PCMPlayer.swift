import AVFoundation
import Foundation
#if SWIFT_PACKAGE
import InkfallCore
#endif

private enum PCMError: Error {
    case invalidAudio
}

// ElevenLabs pcm_24000 is mono signed 16-bit little-endian audio.
final class PCMPlayer {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format: AVAudioFormat
    private let pending = DispatchGroup()
    private var queuedBuffers = 0

    init() throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1) else {
            throw PCMError.invalidAudio
        }
        self.format = format
        engine.attach(node)
        if #available(macOS 27.0, *) {
            try engine.connectNode(node, to: engine.mainMixerNode, format: format)
        } else {
            engine.connect(node, to: engine.mainMixerNode, format: format)
        }
    }

    func append(pcm: Data) throws {
        guard !pcm.isEmpty, pcm.count.isMultiple(of: 2), pcm.count / 2 <= Int(UInt32.max),
              let buffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(pcm.count / 2)
              ), let channel = buffer.floatChannelData?.pointee else {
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
            if !engine.isRunning { try engine.start() }
            if !node.isPlaying {
                if #available(macOS 27.0, *) {
                    try node.playAudio()
                } else {
                    node.play()
                }
            }
            PlaybackSignal.set(true)
        }
        let completion = pending
        completion.enter()
        queuedBuffers += 1
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.queuedBuffers -= 1
                if self.queuedBuffers == 0 { PlaybackSignal.set(false) }
            }
            completion.leave()
        }
    }

    func whenPlayed(_ completion: @escaping () -> Void) {
        pending.notify(queue: .main, execute: completion)
    }

    deinit {
        if queuedBuffers > 0 { PlaybackSignal.set(false) }
        node.stop()
        engine.stop()
    }
}
