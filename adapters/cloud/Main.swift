import Foundation

@main
enum InkfallCloud {
    private static let usage = """
        InkfallCloud openai|openrouter|hf [--model ID] [--voice ID] [--format mp3|wav|pcm]
            [--mode complete|stream] [--no-barge-in] [--dry-run]
        InkfallCloud PROVIDER --list-models
        InkfallCloud PROVIDER --install [--id PROVIDER-suffix] [--model ID] [--voice ID ...] [--format FORMAT]
        Installed speak --describe | --save-key | --forget-key

        Input is Inkfall JSON Lines. Speech sends completed text to the chosen
        provider and may incur charges. Voices are AI generated. Dry runs are offline.
        """
    private static func printJSON<T: Encodable>(_ item: T) throws {
        try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(item) + [10])
    }

    static func main() async {
        do { try await run() } catch {
            let message =
                (error as? CloudError)?.errorDescription ?? "Operation failed. Check the installation or connection."
            fputs("InkfallCloud: \(message)\n", stderr)
            exit(1)
        }
    }

    @MainActor private static func run() async throws {
        var args = CommandLine.arguments.dropFirst()
        if args.contains("--help") || args.contains("-h") {
            print(usage)
            return
        }
        let binary = Bundle.main.executableURL!
        let installed = binary.lastPathComponent == "speak"
        let saved = installed ? try SpeechProfile(directory: binary.deletingLastPathComponent()) : nil
        guard let provider = saved?.provider ?? Provider(rawValue: args.popFirst() ?? "") else {
            throw CloudError(usage)
        }
        if args == ["--list-models"] { return try printJSON(await Catalog.list(provider)) }
        if args == ["--save-key"] {
            try Credential.save(provider)
            print("Saved \(provider.name) key in Keychain.")
            return
        }
        if args == ["--forget-key"] {
            try Credential.forget(provider)
            print("Removed \(provider.name) key from Keychain.")
            return
        }
        var model: String?
        var format: String?
        var id: String?
        var voices = [String]()
        var streamChunks = false
        var bargeIn = true
        var dryRun = false
        var install = false
        var describe = false
        func value() throws -> String {
            guard let next = args.popFirst(), !next.isEmpty, !next.hasPrefix("--") else {
                throw CloudError("Missing option value.")
            }
            return next
        }
        while let option = args.popFirst() {
            switch option {
            case "--install" where !installed: install = true
            case "--id" where !installed: id = try value()
            case "--model": model = try value()
            case "--voice": voices.append(try value())
            case "--format" where !installed: format = try value()
            case "--option" where installed:
                let setting = try value()
                guard setting.hasPrefix("format=") else { throw CloudError("Invalid setting.") }
                format = String(setting.dropFirst(7))
            case "--no-barge-in": bargeIn = false
            case "--mode":
                let mode = try value()
                guard ["stream", "complete"].contains(mode) else { throw CloudError("Invalid mode.") }
                streamChunks = mode == "stream"
            case "--dry-run": dryRun = true
            case "--describe": describe = true
            default: throw CloudError(usage)
            }
        }
        guard install || voices.count <= 1, id == nil || install,
            !install || (!dryRun && !describe && !streamChunks && bargeIn)
        else { throw CloudError(usage) }
        let profile =
            try saved ?? SpeechProfile(provider: provider, id: id, model: model, voices: voices, format: format)
        if install {
            try profile.install(in: AdapterCatalog.root, binary: binary)
            print("Installed \(profile.manifest.id) in \(AdapterCatalog.root.path).")
            return
        }
        if describe { return try printJSON(profile.manifest) }
        let request = try profile.selection(model: model, voice: voices.first, format: format)
        let transport = dryRun ? nil : Transport(request, key: try Credential.read(provider, standalone: !installed))
        // A blocking stdin read must never delay cancellation, network callbacks
        // or audio completion on the main queue.
        var activeStream: CloudStream?
        defer { withExtendedLifetime(activeStream) {} }
        let count: Int = try await withCheckedThrowingContinuation { continuation in
            let stream = CloudStream(request: request, transport: transport, stream: streamChunks, bargeIn: bargeIn) {
                result in
                continuation.resume(with: result)
            }
            activeStream = stream
            DispatchQueue.global(qos: .userInitiated).async {
                while let line = readLine() {
                    DispatchQueue.main.sync { stream.accept(line) }
                }
                DispatchQueue.main.async { stream.finish() }
            }
        }
        if dryRun { fputs("\(provider.name): prepared \(count) request\(count == 1 ? "" : "s") offline.\n", stderr) }
    }
}
