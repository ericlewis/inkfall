import AVFoundation
import Foundation

enum PCMError: LocalizedError {
    case invalidAudio
    case playbackTimeout

    var errorDescription: String? {
        switch self {
        case .invalidAudio: "Invalid 24 kHz PCM audio."
        case .playbackTimeout: "Audio playback timed out."
        }
    }
}

// Both services return mono signed 16-bit little-endian samples.
final class PCMPlayer {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format: AVAudioFormat
    private let pending = DispatchGroup()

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
        try engine.start()
        if #available(macOS 27.0, *) {
            try node.playAudio()
        } else {
            node.play()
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
        let completion = pending
        completion.enter()
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in
            completion.leave()
        }
    }

    func waitForPlayback() throws {
        if pending.wait(timeout: .now() + 300) == .timedOut {
            throw PCMError.playbackTimeout
        }
    }

    func whenPlayed(_ completion: @escaping () -> Void) {
        pending.notify(queue: .main, execute: completion)
    }

    deinit {
        node.stop()
        engine.stop()
    }
}
