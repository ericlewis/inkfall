import Foundation

struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// A checkout builds into .build/. An app carries its helpers and resources
// inside the signed bundle, which stays read-only throughout the session.
struct Tools {
    let bin = Bundle.main.executableURL!.deletingLastPathComponent()
    var bundled: Bool { bin.lastPathComponent == "Helpers" }
    var root: URL { bin.deletingLastPathComponent() }
    var adapter: URL { bin.appendingPathComponent("ElevenLabsSpeaker") }

    func python(_ name: String, _ args: [String]) -> Process {
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        let path = bundled ? "Resources/\(name)" : name == "speak.py" ? "adapters/say/speak.py" : name
        command.arguments = ["-B", root.appendingPathComponent(path).path] + args
        command.environment = safeEnvironment
        return command
    }

    var safeEnvironment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "ELEVENLABS_API_KEY")
        return env
    }

    func capture(pid: String) -> Process {
        python("inkfall.py", ["--unsafe-live"] + (pid.isEmpty ? [] : ["--pid", pid]))
    }

    func speaker(_ options: Options, key: String) throws -> Process {
        var args: [String] = []
        if !options.voice.isEmpty { args += ["--voice", options.voice] }
        if !options.bargeIn { args.append("--no-barge-in") }
        if options.dryRun { args.append("--dry-run") }
        if options.tts == "say" {
            return python("speak.py", ["--mode", options.mode] + args)
        }
        if !bundled { try buildElevenLabs() }
        let command = Process()
        command.executableURL = adapter
        command.arguments = args
        var env = safeEnvironment
        if !options.dryRun { env["ELEVENLABS_API_KEY"] = key }
        command.environment = env
        return command
    }

    private func buildElevenLabs() throws {
        let sources = ["PCMPlayer", "ElevenLabsStream", "ElevenLabsSpeaker"].map {
            root.appendingPathComponent("adapters/elevenlabs/\($0).swift")
        }
        let fm = FileManager.default
        let stamp = try? adapter.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let dates = try sources.map { try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        if let stamp, fm.isExecutableFile(atPath: adapter.path),
           dates.allSatisfy({ ($0 ?? .distantFuture) <= stamp }) { return }

        let temp = bin.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        let build = Process()
        build.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        build.arguments = ["swiftc", "-parse-as-library", "-O"] + sources.map(\.path) + ["-o", temp.path]
        build.environment = safeEnvironment
        try build.run()
        build.waitUntilExit()
        guard build.terminationStatus == 0, rename(temp.path, adapter.path) == 0 else {
            throw Failure("Could not build the ElevenLabs adapter.")
        }
    }
}

@main
enum Inkfall {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.contains("--help") || args.contains("-h") {
            print(Options.usage)
            return
        }
        let options: Options
        do {
            options = try Options.parse(args)
        } catch {
            fputs("inkfall: \(error.localizedDescription)\n", stderr)
            exit(2)
        }

        do {
            let tools = Tools()
            if options.pipe || !options.live {
                // A single filter can inherit the terminal and its signals directly.
                let key = ProcessInfo.processInfo.environment["ELEVENLABS_API_KEY"] ?? ""
                let command = options.pipe ? tools.capture(pid: options.pid) : try tools.speaker(options, key: key)
                if command.environment?["ELEVENLABS_API_KEY"] == nil { unsetenv("ELEVENLABS_API_KEY") }
                let path = command.executableURL!.path
                let argv = ([path] + (command.arguments ?? [])).map { strdup($0) } + [nil]
                argv.withUnsafeBufferPointer { _ = execv(path, $0.baseAddress!) }
                throw Failure("Cannot execute \(path).")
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
