import Foundation

#if SWIFT_PACKAGE
    import InkfallCore
#endif

struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// In a checkout and in a signed app the helpers are siblings of the CLI.
struct Tools {
    private let bin = Bundle.main.executableURL!.deletingLastPathComponent()

    func helper(_ name: String, _ args: [String], key: String? = nil) -> Process {
        let command = Process()
        command.executableURL = bin.appendingPathComponent(name)
        command.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["ELEVENLABS_API_KEY"] = key
        command.environment = env
        return command
    }

    func capture(pid: String, study: Bool = false, early: Bool = false) -> Process {
        var args = ["--unsafe-live"]
        if !pid.isEmpty { args += ["--pid", pid] }
        if study { args.append("--study-sentences") }
        if early { args.append("--early-sentences") }
        return helper("InkfallCapture", args)
    }

    func listEngines(json: Bool) throws {
        let extra = AdapterCatalog.discover { name in
            fputs("inkfall: Ignoring incomplete, invalid or reserved adapter \(name).\n", stderr)
        }
        let engines = SpeechEngine.builtIns + extra
        if json {
            struct Entry: Encodable {
                let installed: Bool
                let source: String
                let manifest: AdapterManifest
            }
            let items = engines.map { engine -> Entry in
                var manifest = engine.manifest
                if engine == .say {
                    manifest.voices = LocalVoice.installed().map { SpeechEngine.Choice($0.name, $0.name) }
                }
                return Entry(
                    installed: engine.available(in: bin), source: engine.directory == nil ? "built-in" : "drop-in",
                    manifest: manifest)
            }
            try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(items) + [10])
            return
        }
        for engine in engines {
            let status = engine.available(in: bin) ? "installed" : "not installed"
            print("\(engine.id) — \(engine.name) (\(status))")
            if let directory = engine.directory { print("  Adapter: \(directory.path)") }
            if engine == .say { print("  Voices: say -v '?'") }
            if engine.requiresKey { print("  --voice VOICE_ID  Requires ELEVENLABS_API_KEY") }
            if engine.supportsChunks {
                print(engine == .say ? "  --mode complete|stream|early" : "  --mode complete|stream")
            }
            if engine.supportsBargeIn { print("  --no-barge-in") }
            if engine.supportsDryRun { print("  --dry-run") }
            for option in engine.options {
                print("  --option \(option.id)=\(option.choices.map(\.id).joined(separator: "|"))  \(option.name)")
            }
            for model in engine.models { print("  --model \(model.id)  \(model.name)") }
            for voice in engine.voices { print("  --voice \(voice.id)  \(voice.name)") }
            if let range = engine.speedRange { print("  --speed \(range.lowerBound)–\(range.upperBound)") }
        }
    }

    func speaker(_ options: Options, key: String) throws -> Process {
        guard let selection = options.selection else { throw Failure("No voice selected.") }
        let engine = selection.engine
        guard engine.available(in: bin) else {
            if engine.directory != nil { throw Failure("Adapter changed or disappeared. Run --list-engines.") }
            if !engine.models.isEmpty {
                throw Failure("\(engine.name) is not installed. Run ./adapters/\(engine.id)/setup.sh first.")
            }
            throw Failure("Missing \(engine.name) player. Rebuild Inkfall.")
        }
        var args = engine.supportsChunks ? ["--mode", options.mode] : []
        args += selection.arguments
        if !options.bargeIn && engine.supportsBargeIn { args.append("--no-barge-in") }
        if options.dryRun { args.append("--dry-run") }
        if let directory = engine.directory {
            let command = Process()
            command.executableURL = directory.appendingPathComponent("speak")
            command.arguments = args
            // The service stdout pipe is reserved for menu status messages.
            if options.service { command.standardOutput = FileHandle.nullDevice }
            // Do not hand inherited credentials to third-party adapters.
            var env = ProcessInfo.processInfo.environment.filter { ["HOME", "LANG", "TMPDIR"].contains($0.key) }
            env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
            command.environment = env
            return command
        }
        return helper(engine.helper, args, key: engine.requiresKey && !options.dryRun ? key : nil)
    }
}

package enum InkfallCLI {
    private static func execute(_ command: Process) throws -> Never {
        // A single filter inherits the terminal and its signals directly.
        let path = command.executableURL!.path
        let argv = ([path] + (command.arguments ?? [])).map { strdup($0) } + [nil]
        let envp = (command.environment ?? [:]).map { strdup("\($0.key)=\($0.value)") } + [nil]
        argv.withUnsafeBufferPointer { arguments in
            envp.withUnsafeBufferPointer { _ = execve(path, arguments.baseAddress!, $0.baseAddress!) }
        }
        throw Failure("Cannot execute \(path).")
    }

    package static func run(routeProvider: HeadphoneRouteProvider = .system) {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.contains("--help") || args.contains("-h") {
            print(Options.usage)
            return
        }
        let tools = Tools()
        do {
            if args == ["--list-engines"] || args == ["--list-engines", "--json"] {
                try tools.listEngines(json: args.count == 2)
                return
            }
            if args == ["--adapter-dir"] {
                print(AdapterCatalog.root.path)
                return
            }
            if args.first == "--discover", args.count == 2, !args[1].isEmpty, !args[1].hasPrefix("--") {
                try execute(tools.helper("InkfallCapture", args))
            }
            let options: Options
            do {
                options = try Options.parse(args)
            } catch {
                fputs("inkfall: \(error.localizedDescription)\n", stderr)
                exit(2)
            }
            if options.pipe || options.study {
                try execute(tools.capture(pid: options.pid, study: options.study, early: options.mode == "early"))
            }
            if !options.live {
                let key = ProcessInfo.processInfo.environment["ELEVENLABS_API_KEY"] ?? ""
                try execute(tools.speaker(options, key: key))
            }
            let session = Session(options: options, routeProvider: routeProvider)
            try session.start()
            dispatchMain()
        } catch {
            fputs("inkfall: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
