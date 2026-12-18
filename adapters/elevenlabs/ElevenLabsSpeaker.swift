import Foundation
import InkfallCore

private func diagnostic(_ message: String) {
    FileHandle.standardError.write(Data(("ElevenLabs: \(message)\n").utf8))
}

@main
struct ElevenLabsSpeaker {
    static func main() throws {
        if CommandLine.arguments.dropFirst() == ["--describe"] {
            return try SpeechEngine.elevenLabs.describe()
        }
        let environment = ProcessInfo.processInfo.environment
        var args = CommandLine.arguments.dropFirst()
        var voice = environment["ELEVENLABS_VOICE_ID"]
        var bargeIn = true
        var dryRun = false
        while let option = args.popFirst() {
            switch option {
            case "--voice":
                guard let value = args.popFirst() else {
                    diagnostic("--voice requires a voice ID")
                    exit(2)
                }
                voice = value
            case "--no-barge-in": bargeIn = false
            case "--dry-run": dryRun = true
            case "--help", "-h":
                print("Usage: ElevenLabsSpeaker [--voice VOICE_ID] [--no-barge-in] [--dry-run]")
                print("  --no-barge-in  Finish current and queued speech when a new Skydive request arrives.")
                return
            default:
                diagnostic("Unknown option. Use --help for usage.")
                exit(2)
            }
        }

        let key = dryRun ? nil : environment["ELEVENLABS_API_KEY"]
        guard dryRun || key?.isEmpty == false else {
            diagnostic("Set ELEVENLABS_API_KEY to enable speech.")
            exit(2)
        }
        guard let voice = voice ?? (dryRun ? "preview" : nil),
            voice.range(of: #"^[A-Za-z0-9_-]{1,128}\z"#, options: .regularExpression) != nil
        else {
            diagnostic("Pass a voice ID with --voice or set ELEVENLABS_VOICE_ID.")
            exit(2)
        }

        let stream = ElevenLabsStream(voice: voice, key: key, bargeIn: bargeIn) { result in
            switch result {
            case .success(let count):
                if dryRun {
                    diagnostic(
                        count == 1
                            ? "Prepared 1 request without sending it."
                            : "Prepared \(count) requests without sending them.")
                }
                exit(0)
            case .failure(let error):
                diagnostic(error.localizedDescription)
                exit(1)
            }
        }
        // Keep accepting new requests while a previous line is playing.
        DispatchQueue.global(qos: .userInitiated).async {
            while let line = readLine() {
                DispatchQueue.main.sync { stream.accept(line) }
            }
            DispatchQueue.main.async { stream.finish() }
        }
        dispatchMain()
    }
}
