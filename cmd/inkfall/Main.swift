import Foundation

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

    func capture(pid: String) -> Process {
        helper("InkfallCapture", ["--unsafe-live"] + (pid.isEmpty ? [] : ["--pid", pid]))
    }

    func listEngines() {
        for engine in SpeechEngine.all {
            let status = engine.available(in: bin) ? "installed" : "not installed"
            print("\(engine.id) — \(engine.name) (\(status))")
            for model in engine.models { print("  --model \(model.id)  \(model.name)") }
            for voice in engine.voices { print("  --voice \(voice.id)  \(voice.name)") }
            if let range = engine.speedRange { print("  --speed \(range.lowerBound)–\(range.upperBound)") }
        }
    }

    func speaker(_ options: Options, key: String) throws -> Process {
        guard let selection = options.selection else { throw Failure("No voice selected.") }
        let engine = selection.engine
        guard engine.available(in: bin) else {
            if !engine.models.isEmpty {
                throw Failure("\(engine.name) is not installed. Run ./adapters/\(engine.id)/setup.sh first.")
            }
            throw Failure("Missing \(engine.name) player. Rebuild Inkfall.")
        }
        var args = engine.supportsChunks ? ["--mode", options.mode] : []
        args += selection.arguments
        if !options.bargeIn { args.append("--no-barge-in") }
        if options.dryRun { args.append("--dry-run") }
        return helper(engine.helper, args, key: engine.requiresKey && !options.dryRun ? key : nil)
    }
}

@main
enum Inkfall {
    private static func execute(_ command: Process) throws -> Never {
        // A single filter inherits the terminal and its signals directly.
        if command.environment?["ELEVENLABS_API_KEY"] == nil { unsetenv("ELEVENLABS_API_KEY") }
        let path = command.executableURL!.path
        let argv = ([path] + (command.arguments ?? [])).map { strdup($0) } + [nil]
        argv.withUnsafeBufferPointer { _ = execv(path, $0.baseAddress!) }
        throw Failure("Cannot execute \(path).")
    }

    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.contains("--help") || args.contains("-h") {
            print(Options.usage)
            return
        }
        let tools = Tools()
        if args == ["--list-engines"] { tools.listEngines(); return }
        do {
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
            if options.pipe { try execute(tools.capture(pid: options.pid)) }
            if !options.live {
                let key = ProcessInfo.processInfo.environment["ELEVENLABS_API_KEY"] ?? ""
                try execute(tools.speaker(options, key: key))
            }
            let session = Session(options: options)
            try session.start()
            dispatchMain()
        } catch {
            fputs("inkfall: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
