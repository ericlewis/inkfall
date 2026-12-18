import Foundation

struct Options {
    static let usage = """
    Usage: ./run.sh --unsafe-live [--pid PID] [--pipe | --tts say|elevenlabs] [options]
           ./run.sh --stdin [--tts say|elevenlabs] [options]

      --unsafe-live     Attach to Skydive. LLDB pauses the app to copy each event.
      --pipe            Write JSON Lines to stdout without speech (also --tts none).
      --stdin           Read JSON Lines from stdin without attaching to Skydive.
      --tts say         Use macOS speech locally (default).
      --tts elevenlabs  Send completed lines to ElevenLabs using ELEVENLABS_API_KEY.
      --voice NAME      Mac voice name or ElevenLabs voice ID (or ELEVENLABS_VOICE_ID).
      --mode MODE       complete (default) or stream (sentence chunks for say).
      --no-barge-in     Finish current and queued speech when a new request arrives.
      --dry-run         Skip speech and API calls. --unsafe-live still attaches.
    """

    var live = false
    var pipe = false
    var bargeIn = true
    var dryRun = false
    var service = false
    var tts = ""
    var mode = ""
    var voice = ""
    var pid = ""

    static func validVoiceID(_ id: String) -> Bool {
        id.range(of: #"^[A-Za-z0-9_-]{1,128}\z"#, options: .regularExpression) != nil
    }

    static func parse(_ args: [String]) throws -> Options {
        var remaining = args[...]
        var options = Options()
        var hasInput = false

        func value(for flag: String) throws -> String {
            guard let value = remaining.popFirst(), !value.isEmpty, !value.hasPrefix("--") else {
                throw Failure("Missing value for \(flag).")
            }
            return value
        }

        while let flag = remaining.popFirst() {
            switch flag {
            case "--unsafe-live", "--stdin":
                guard !hasInput else { throw Failure("Select either --unsafe-live or --stdin.") }
                hasInput = true
                options.live = flag == "--unsafe-live"
            case "--service":
                guard !options.service else { throw Failure("Duplicate --service.") }
                options.service = true
            case "--pipe", "--tts":
                guard options.tts.isEmpty else { throw Failure("Select either --pipe or --tts.") }
                options.tts = flag == "--pipe" ? "none" : try value(for: flag)
            case "--pid": options.pid = try value(for: flag)
            case "--mode": options.mode = try value(for: flag)
            case "--voice": options.voice = try value(for: flag)
            case "--no-barge-in": options.bargeIn = false
            case "--dry-run": options.dryRun = true
            default: throw Failure("Unknown option \(flag). Use --help for usage.")
            }
        }

        guard hasInput else {
            throw Failure("Use --unsafe-live for Skydive or --stdin for piped JSON Lines.")
        }
        if !options.pid.isEmpty {
            guard options.live, let pid = Int32(options.pid), pid > 0, String(pid) == options.pid else {
                throw Failure("--pid requires --unsafe-live and a positive process ID.")
            }
        }
        if options.service {
            guard options.live, options.tts.isEmpty, options.mode.isEmpty, options.voice.isEmpty,
                  !options.dryRun, options.bargeIn else {
                throw Failure("Use --service with --unsafe-live and an optional --pid only.")
            }
            return options
        }

        if options.mode.isEmpty { options.mode = "complete" }
        guard options.mode == "complete" || options.mode == "stream" else {
            throw Failure("Choose --mode complete or --mode stream.")
        }
        switch options.tts {
        case "", "say":
            options.tts = "say"
        case "none":
            guard options.live, options.mode == "complete", options.voice.isEmpty,
                  !options.dryRun, options.bargeIn else {
                throw Failure("Use --pipe with --unsafe-live and no speech options.")
            }
            options.pipe = true
        case "elevenlabs":
            guard options.mode == "complete" else {
                throw Failure("Only say supports --mode stream.")
            }
            let env = ProcessInfo.processInfo.environment
            if options.voice.isEmpty { options.voice = env["ELEVENLABS_VOICE_ID"] ?? "" }
            if !options.dryRun {
                guard env["ELEVENLABS_API_KEY"]?.isEmpty == false else {
                    throw Failure("Set ELEVENLABS_API_KEY for ElevenLabs playback.")
                }
                guard !options.voice.isEmpty else {
                    throw Failure("Pass --voice VOICE_ID or set ELEVENLABS_VOICE_ID.")
                }
            }
            if !options.voice.isEmpty && !validVoiceID(options.voice) {
                throw Failure("Invalid ElevenLabs voice ID.")
            }
        default:
            throw Failure("Choose --tts say, --tts elevenlabs, or --pipe.")
        }
        return options
    }
}
