import Foundation

struct CloudError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum Provider: String, CaseIterable {
    case openai, openrouter, hf

    var name: String {
        switch self {
        case .openai: return "OpenAI"
        case .openrouter: return "OpenRouter"
        case .hf: return "Hugging Face"
        }
    }

    var variable: String {
        switch self {
        case .openai: return "OPENAI_API_KEY"
        case .openrouter: return "OPENROUTER_API_KEY"
        case .hf: return "HF_TOKEN"
        }
    }

    var endpoint: URL {
        switch self {
        case .openai: return URL(string: "https://api.openai.com/v1/audio/speech")!
        case .openrouter: return URL(string: "https://openrouter.ai/api/v1/audio/speech")!
        case .hf: return URL(string: "https://router.huggingface.co/v1/audio/speech")!
        }
    }

    var defaultModels: [String] {
        switch self {
        case .openai: return ["gpt-realtime-2.1-mini", "gpt-4o-mini-tts"]
        case .openrouter: return ["qwen/qwen3-tts-1.7b"]
        case .hf: return ["hexgrad/Kokoro-82M"]
        }
    }

    var defaultVoices: [String] {
        switch self {
        case .openai: return ["marin", "cedar", "alloy", "ash", "ballad", "coral", "echo", "sage", "shimmer", "verse"]
        case .openrouter:
            return ["vivian", "serena", "uncle_fu", "dylan", "eric", "ryan", "aiden", "ono_anna", "sohee"]
        case .hf: return ["af_heart", "af_bella", "af_nova", "af_sky", "am_michael", "am_adam", "bf_emma", "bm_george"]
        }
    }
}

// Each installed profile has one compatible set of voices. Manifest choice
// names retain upstream IDs, including slashes that aren't legal choice IDs.
struct SpeechProfile {
    typealias Choice = SpeechEngine.Choice
    let provider: Provider
    let manifest: AdapterManifest

    init(
        provider: Provider, id: String? = nil, model: String? = nil, voices: [String] = [],
        format: String? = nil
    ) throws {
        let id = id ?? provider.rawValue
        guard id == provider.rawValue || id.hasPrefix(provider.rawValue + "-"),
            AdapterManifest.validID(id)
        else { throw CloudError("Use the provider ID or append a lowercase suffix with a hyphen.") }
        let models = model.map { [$0] } ?? provider.defaultModels
        let defaults = model.map(provider.defaultModels.contains) ?? true
        let names = voices.isEmpty && defaults ? provider.defaultVoices : voices
        if provider == .openai {
            guard models.allSatisfy(provider.defaultModels.contains), names.allSatisfy(provider.defaultVoices.contains),
                format == nil
            else { throw CloudError("Choose a supported OpenAI voice and model. OpenAI uses 24 kHz PCM.") }
        }
        guard
            models.allSatisfy({
                $0.range(
                    of: #"^[A-Za-z0-9][A-Za-z0-9_.-]*(/[A-Za-z0-9][A-Za-z0-9_.-]*)?(:[A-Za-z0-9_.-]+)?\z"#,
                    options: .regularExpression) != nil
            }),
            names.allSatisfy({
                !$0.isEmpty && !$0.hasPrefix("-") && $0.rangeOfCharacter(from: .controlCharacters) == nil
            }),
            Set(names).count == names.count
        else { throw CloudError("Invalid model name or voice list.") }
        if let format, !["mp3", "wav", "pcm"].contains(format) {
            throw CloudError("Use mp3, wav or pcm for the audio format.")
        }
        let choices = models.map { model -> Choice in
            let slug = model.components(separatedBy: "/").last!.replacingOccurrences(of: ":", with: "-")
            return Choice(slug, model)
        }
        let offered = names.enumerated().map { index, voice -> Choice in
            let valid = voice.range(of: #"^[A-Za-z0-9][A-Za-z0-9_.-]{0,95}\z"#, options: .regularExpression) != nil
            return Choice(valid ? voice : "voice-\(index + 1)", voice)
        }
        var options: [AdapterManifest.Option] = []
        if let format {
            options.append(.init(id: "format", name: "Audio format", choices: [.init(format, format)]))
        }
        let label =
            id == provider.rawValue ? provider.name : "\(provider.name) · \(id.dropFirst(provider.rawValue.count + 1))"
        self.provider = provider
        manifest = AdapterManifest(
            version: 1, id: id, name: label, models: choices, voices: offered,
            speed: nil, features: ["stream", "barge-in", "dry-run"], options: options)
    }

    init(directory: URL) throws {
        let id = directory.lastPathComponent
        guard let provider = Provider(rawValue: String(id.prefix { $0 != "-" })),
            let engine = AdapterCatalog.installed(id, in: directory.deletingLastPathComponent()),
            !engine.models.isEmpty
        else { throw CloudError("Invalid cloud adapter installation.") }
        self.provider = provider
        self.manifest = engine.manifest
    }

    func install(in root: URL, binary: URL) throws {
        let files = FileManager.default
        let destination = root.appendingPathComponent(manifest.id, isDirectory: true)
        let directory = root.appendingPathComponent(".install-" + UUID().uuidString)
        let data = try JSONEncoder().encode(manifest)
        guard data.count <= 128 * 1024, manifest.engine(at: destination, revision: "") != nil else {
            throw CloudError("This profile exceeds Inkfall's manifest limits. Use shorter names or fewer voices.")
        }
        guard !files.fileExists(atPath: destination.path) else {
            throw CloudError("Adapter already exists. Move it aside or use a different --id.")
        }
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        try files.createDirectory(
            at: directory, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }
        try data.write(to: directory.appendingPathComponent("adapter.json"))
        try files.copyItem(at: binary, to: directory.appendingPathComponent("speak"))
        try files.moveItem(at: directory, to: destination)
    }

    func selection(model: String?, voice: String?, format: String?) throws -> SpeechRequest {
        func select(_ choices: [Choice], _ id: String?) throws -> String? {
            guard let id else { return choices.first?.name }
            guard let choice = choices.first(where: { $0.id == id || $0.name == id }) else {
                throw CloudError("Unknown model or voice for this profile.")
            }
            return choice.name
        }
        guard let selected = try select(manifest.models ?? [], model) else { throw CloudError("Missing model.") }
        let chosen = try select(manifest.voices ?? [], voice)
        let options = manifest.options?.first { $0.id == "format" }?.choices ?? []
        let output = try select(options, format)
        return try SpeechRequest(provider: provider, model: selected, voice: chosen, format: output)
    }
}
