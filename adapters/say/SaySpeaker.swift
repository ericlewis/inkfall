import Foundation
import InkfallCore

@main
struct SaySpeaker {
    private static func usageError(_ message: String) -> Never {
        fputs("SaySpeaker: \(message)\n", stderr)
        exit(2)
    }

    static func main() throws {
        if CommandLine.arguments.dropFirst() == ["--describe"] {
            let voices = LocalVoice.installed().map { SpeechEngine.Choice($0.name, $0.name) }
            return try SpeechEngine.say.describe(voices: voices)
        }
        var args = CommandLine.arguments.dropFirst()
        var voice: String?
        var streamChunks = false
        var early = false
        var bargeIn = true
        var dryRun = false
        while let flag = args.popFirst() {
            switch flag {
            case "--voice":
                guard let name = args.popFirst(), !name.isEmpty, !name.hasPrefix("--") else {
                    usageError("--voice requires a voice name.")
                }
                voice = name
            case "--mode":
                guard let value = args.popFirst(), ["complete", "stream", "early"].contains(value) else {
                    usageError("--mode requires complete, stream or early.")
                }
                streamChunks = value == "stream"
                early = value == "early"
            case "--no-barge-in": bargeIn = false
            case "--dry-run": dryRun = true
            case "-h", "--help":
                print("Usage: SaySpeaker [--voice NAME] [--mode complete|stream|early] [--no-barge-in] [--dry-run]")
                print("  --no-barge-in  Finish current and queued speech when a new Skydive request arrives.")
                return
            default: usageError("Unknown option. Use --help for usage.")
            }
        }

        let stream = SayStream(voice: voice, stream: streamChunks, early: early, bargeIn: bargeIn, dryRun: dryRun) {
            result in
            switch result {
            case .success(let count):
                if dryRun { fputs("accepted \(count) utterance\(count == 1 ? "" : "s")\n", stderr) }
                exit(0)
            case .failure(let error):
                fputs("SaySpeaker: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        signal(SIGPIPE, SIG_IGN)
        let signals: [DispatchSourceSignal] = [SIGINT, SIGTERM, SIGHUP].map { number in
            signal(number, { _ in })
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { stream.stop() }
            source.resume()
            return source
        }
        DispatchQueue.global(qos: .userInitiated).async {
            while let line = readLine() {
                DispatchQueue.main.sync { stream.accept(line) }
            }
            DispatchQueue.main.async { stream.finish() }
        }
        withExtendedLifetime(signals) {
            dispatchMain()
        }
    }
}
