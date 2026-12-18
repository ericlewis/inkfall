import Foundation

// The menu and CLI both select from this catalog. Only registered helpers
// can receive replies. Never derive an executable path from a control event.
struct SpeechEngine: Identifiable, Equatable {
    struct Choice: Identifiable, Equatable {
        let id: String
        let name: String

        init(_ id: String, _ name: String) {
            self.id = id
            self.name = name
        }
    }

    let id: String
    let name: String
    let helper: String
    var models: [Choice] = []
    var voices: [Choice] = []
    var speedRange: ClosedRange<Double>?
    var supportsChunks = false
    var requiresKey = false

    static let say = SpeechEngine(id: "say", name: "macOS", helper: "SaySpeaker", supportsChunks: true)
    static let elevenLabs = SpeechEngine(id: "elevenlabs", name: "ElevenLabs",
                                          helper: "ElevenLabsSpeaker", requiresKey: true)
    static let voca = SpeechEngine(
        id: "voca", name: "Voca", helper: "voca/speak",
        models: [Choice("tiny", "Tiny Voca"), Choice("micro", "Micro Voca")],
        // This order is the ONNX voice tensor index.
        voices: [Choice("a000", "Assistant · Female"), Choice("am6", "Assistant · Male"),
                 Choice("nf2", "News · Female"), Choice("nm2", "News · Male"),
                 Choice("sf1", "Story · Female"), Choice("sm3", "Story · Male"),
                 Choice("pf4", "Promo · Female"), Choice("pm2", "Promo · Male")],
        speedRange: 0.8...1.5)
    static let all = [say, voca, elevenLabs]

    static func named(_ id: String) -> Self? { all.first { $0.id == id } }

    func available(in directory: URL) -> Bool {
        FileManager.default.isExecutableFile(atPath: directory.appendingPathComponent(helper).path)
    }

    // The first model and voice are the defaults for a catalog-backed engine.
    func select(model: String? = nil, voice: String = "", speed: Double? = nil,
                dryRun: Bool = false) -> SpeechSelection? {
        if let model, !models.contains(where: { $0.id == model }) { return nil }
        if let speed, speedRange?.contains(speed) != true { return nil }
        let chosen = voice.isEmpty ? voices.first?.id ?? "" : voice
        guard chosen.utf8.count <= 256, !chosen.hasPrefix("-"),
              chosen.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        if !voices.isEmpty && !voices.contains(where: { $0.id == chosen }) { return nil }
        if requiresKey && !(dryRun && chosen.isEmpty) &&
            chosen.range(of: #"^[A-Za-z0-9_-]{1,128}\z"#, options: .regularExpression) == nil { return nil }
        return SpeechSelection(engine: self, model: model ?? models.first?.id, voice: chosen, speed: speed)
    }
}

struct SpeechSelection: Equatable {
    let engine: SpeechEngine
    let model: String?
    let voice: String
    let speed: Double?

    var arguments: [String] {
        var args: [String] = []
        if let model { args += ["--model", model] }
        if !voice.isEmpty { args += ["--voice", voice] }
        if let speed { args += ["--speed", String(speed)] }
        return args
    }
}
