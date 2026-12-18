import Foundation

// A private menu-service pipe carries playback transitions. macOS say
// runs in a child, so report that child's PID for output verification.
enum PlaybackSignal {
    private static let enabled = ProcessInfo.processInfo.environment["INKFALL_PLAYBACK_EVENTS"] == "1"

    static func set(_ active: Bool, child: pid_t? = nil) {
        guard enabled else { return }
        let started = child.map { "speaking:\($0)" } ?? "speaking"
        try? FileHandle.standardOutput.write(contentsOf: Data((active ? started + "\n" : "quiet\n").utf8))
    }
}

// Bundled voices and data-only manifests use the same selection rules.
struct SpeechEngine: Identifiable, Equatable {
    struct Choice: Identifiable, Equatable, Codable {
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
    var supportsBargeIn = true
    var supportsDryRun = true
    var options: [AdapterManifest.Option] = []
    var directory: URL?
    var revision: String?

    var manifest: AdapterManifest {
        var features = [String]()
        if supportsBargeIn { features.append("barge-in") }
        if supportsDryRun { features.append("dry-run") }
        if supportsChunks { features.append("stream") }
        return AdapterManifest(version: 1, id: id, name: name, models: models, voices: voices,
                               speed: speedRange.map { .init(min: $0.lowerBound, max: $0.upperBound) },
                               features: features, options: options)
    }

    func describe(voices: [Choice]? = nil) throws {
        var description = manifest
        if let voices { description.voices = voices }
        try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(description) + [10])
    }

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
    static let builtIns = [say, voca, elevenLabs]

    static func named(_ id: String) -> Self? {
        builtIns.first { $0.id == id } ?? AdapterCatalog.installed(id)
    }

    func available(in bin: URL) -> Bool {
        if directory != nil { return AdapterCatalog.installed(id) == self }
        return FileManager.default.isExecutableFile(atPath: bin.appendingPathComponent(helper).path)
    }

    // The first model and voice are the defaults for a catalog-backed engine.
    func select(model: String? = nil, voice: String = "", speed: Double? = nil,
                settings: [String: String] = [:], dryRun: Bool = false) -> SpeechSelection? {
        if dryRun && !supportsDryRun { return nil }
        if directory != nil, voices.isEmpty, !voice.isEmpty { return nil }
        var resolved: [String: String] = [:]
        for option in options {
            guard let value = settings[option.id] ?? option.choices.first?.id,
                  option.choices.contains(where: { $0.id == value }) else { return nil }
            resolved[option.id] = value
        }
        guard settings.keys.allSatisfy({ resolved[$0] != nil }) else { return nil }
        if let model, !models.contains(where: { $0.id == model }) { return nil }
        if let speed, speedRange?.contains(speed) != true { return nil }
        let chosen = voice.isEmpty ? voices.first?.id ?? "" : voice
        guard chosen.utf8.count <= 256, !chosen.hasPrefix("-"),
              chosen.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        if !voices.isEmpty && !voices.contains(where: { $0.id == chosen }) { return nil }
        if requiresKey && !(dryRun && chosen.isEmpty) &&
            chosen.range(of: #"^[A-Za-z0-9_-]{1,128}\z"#, options: .regularExpression) == nil { return nil }
        return SpeechSelection(engine: self, model: model ?? models.first?.id, voice: chosen, speed: speed, settings: resolved)
    }
}

struct SpeechSelection: Equatable {
    let engine: SpeechEngine
    let model: String?
    let voice: String
    let speed: Double?
    var settings: [String: String] = [:]

    var arguments: [String] {
        var args: [String] = []
        if let model { args += ["--model", model] }
        if !voice.isEmpty { args += ["--voice", voice] }
        if let speed { args += ["--speed", String(speed)] }
        for (name, value) in settings.sorted(by: { $0.key < $1.key }) {
            args += ["--option", "\(name)=\(value)"]
        }
        return args
    }
}
