import Foundation
import JavaScriptCore

private enum VocaError: Error { case setup, pronunciation, synthesis }

private final class Synthesizer {
    private let model: OpaquePointer
    private let frontend: JSValue
    private let voice: Int64
    private let speed: Float
    private var chunks = ArraySlice<[[Int64]]>()

    init(root: URL, name: String, voice: Int64, speed: Float) throws {
        let script = try String(contentsOf: root.appendingPathComponent("frontend.bundle.js"), encoding: .utf8)
        guard let context = JSContext() else { throw VocaError.setup }
        context.evaluateScript(script)
        guard context.exception == nil,
            let api = context.objectForKeyedSubscript("Voca"), api.isObject,
            let handle = voca_open(root.appendingPathComponent(name + ".onnx").path)
        else {
            throw VocaError.setup
        }
        frontend = api
        model = handle
        self.voice = voice
        self.speed = speed
    }

    deinit { voca_close(model) }

    func render(_ text: String?) throws -> VocaStream.Chunk {
        try autoreleasepool {
            if let text {
                guard let parts = frontend.invokeMethod("chunks", withArguments: [text])?.toArray() as? [[[Int64]]]
                else {
                    throw VocaError.pronunciation
                }
                chunks = parts[...]
            }
            guard let part = chunks.popFirst() else { return .init(pcm: Data(), more: false) }
            guard part.count == 2, part[0].count == part[1].count else { throw VocaError.pronunciation }
            var pcm = Data(count: 24_000 * 32 * MemoryLayout<Int16>.size)
            let frames = pcm.withUnsafeMutableBytes { bytes -> Int in
                let output = bytes.bindMemory(to: Int16.self)
                return voca_render(
                    model, part[0], part[1], part[0].count, voice, speed, output.baseAddress, output.count)
            }
            guard frames > 0 else { throw VocaError.synthesis }
            pcm.count = frames * MemoryLayout<Int16>.size
            return .init(pcm: pcm, more: !chunks.isEmpty)
        }
    }
}

private func diagnostic(_ text: String) {
    FileHandle.standardError.write(Data("Voca: \(text)\n".utf8))
}

@main
struct VocaSpeaker {
    static let engine = SpeechEngine.voca
    static let usage = """
        Usage: voca [--model tiny|micro] [--voice NAME] [--speed RATE]
                    [--no-barge-in] [--dry-run | --pcm]

        Read Inkfall JSON Lines on stdin. Default: Tiny Voca English, a000, speed 1.
        Voices: assistant a000/am6, news nf2/nm2, story sf1/sm3, promo pf4/pm2.
          --speed          Speaking rate from 0.8 to 1.5.
          --no-barge-in    Let active and queued speech finish after a new request.
          --dry-run        Synthesize silently and count the resulting chunks.
          --pcm            Write 24 kHz mono signed 16-bit little-endian PCM to stdout.
        """

    static func main() throws {
        if CommandLine.arguments.dropFirst() == ["--describe"] {
            return try engine.describe()
        }
        var model = engine.models[0].id
        var voice = 0
        var speed: Float = 1
        var bargeIn = true
        var dryRun = false
        var pcm = false
        var args = CommandLine.arguments.dropFirst()
        func invalid() -> Never {
            diagnostic("Invalid options. See --help.")
            exit(2)
        }
        while let flag = args.popFirst() {
            switch flag {
            case "--help", "-h":
                print(usage)
                return
            case "--model":
                guard let value = args.popFirst(), engine.models.contains(where: { $0.id == value }) else { invalid() }
                model = value
            case "--voice":
                guard let value = args.popFirst(), let index = engine.voices.firstIndex(where: { $0.id == value })
                else { invalid() }
                voice = index
            case "--speed":
                guard let value = args.popFirst(), let rate = Double(value), engine.speedRange?.contains(rate) == true
                else { invalid() }
                speed = Float(rate)
            case "--no-barge-in": bargeIn = false
            case "--dry-run": dryRun = true
            case "--pcm": pcm = true
            default: invalid()
            }
        }
        if dryRun && pcm { invalid() }

        let bin = Bundle.main.executableURL!.deletingLastPathComponent()
        let parent = bin.deletingLastPathComponent()
        let root =
            parent.lastPathComponent == "Helpers"
            ? parent.deletingLastPathComponent().appendingPathComponent("Resources/voca") : bin
        guard let synthesizer = try? Synthesizer(root: root, name: model, voice: Int64(voice), speed: speed) else {
            diagnostic("Could not load the model or pronunciation data. Run adapters/voca/setup.sh.")
            exit(1)
        }
        var player: PCMPlayer?
        let stream = VocaStream(
            bargeIn: bargeIn, render: synthesizer.render,
            play: { data, done in
                if dryRun { return done() }
                if pcm {
                    try FileHandle.standardOutput.write(contentsOf: data)
                    return done()
                }
                if player == nil { player = try PCMPlayer() }
                try player?.append(pcm: data)
                player?.whenPlayed(done)
            }, stop: { player = nil },
            completion: { success, count in
                if !success {
                    diagnostic("Speech failed. Check the input size, model and audio output.")
                    exit(1)
                }
                if dryRun { diagnostic("Synthesized \(count) chunk\(count == 1 ? "" : "s").") }
                exit(0)
            })
        DispatchQueue.global(qos: .userInitiated).async {
            while let line = readLine() {
                DispatchQueue.main.sync { stream.accept(line) }
            }
            DispatchQueue.main.async { stream.finish() }
        }
        dispatchMain()
    }
}
