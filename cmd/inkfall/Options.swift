import Foundation

struct Options {
    static let usage = """
    Usage: ./run.sh --unsafe-live [--pid PID] [--pipe | --tts ENGINE] [options]
           ./run.sh --discover /path/to/Skydive.app
           ./run.sh --stdin [--tts ENGINE] [options]

      --discover APP    Check a Skydive bundle without attaching.
      --unsafe-live     Attach to Skydive. LLDB pauses the app to copy each event.
      --pipe            Write JSON Lines to stdout without speech (also --tts none).
      --stdin           Read JSON Lines from stdin without attaching to Skydive.
      --list-engines    Show installation status and Voca models, voices and speeds.
      --tts voca        Use optional local Voca speech (install with adapters/voca/setup.sh).
      --model ID        Voca model: tiny (default) or micro.
      --speed RATE      Voca speaking rate, 0.8 through 1.5 (default 1).
      --tts say         Use macOS speech locally (default).
      --tts elevenlabs  Send completed lines to ElevenLabs using ELEVENLABS_API_KEY.
      --voice NAME      Mac voice name, local voice ID or ElevenLabs voice ID.
      --mode MODE       complete (default) or stream (sentence chunks for say).
      --no-barge-in     Finish current and queued speech when a new request arrives.
      --dry-run         Skip playback and API calls. Voca still synthesizes locally.
                        --unsafe-live still attaches.
    """

    var live = false
    var pipe = false
    var bargeIn = true
    var dryRun = false
    var service = false
    var selection: SpeechSelection?
    var mode = ""
    var pid = ""

    static func parse(_ args: [String]) throws -> Options {
        var remaining = args[...]
        var options = Options()
        var hasInput = false
        var tts = ""
        var voice = ""
        var model: String?
        var speed: Double?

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
                guard tts.isEmpty else { throw Failure("Select either --pipe or --tts.") }
                tts = flag == "--pipe" ? "none" : try value(for: flag)
            case "--pid": options.pid = try value(for: flag)
            case "--mode": options.mode = try value(for: flag)
            case "--model": model = try value(for: flag)
            case "--speed":
                guard let rate = Double(try value(for: flag)), rate.isFinite else {
                    throw Failure("Invalid speaking rate.")
                }
                speed = rate
            case "--voice": voice = try value(for: flag)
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
            guard options.live, tts.isEmpty, options.mode.isEmpty, voice.isEmpty,
                  model == nil, speed == nil,
                  !options.dryRun, options.bargeIn else {
                throw Failure("Use --service with --unsafe-live and an optional --pid only.")
            }
            return options
        }

        if options.mode.isEmpty { options.mode = "complete" }
        guard options.mode == "complete" || options.mode == "stream" else {
            throw Failure("Choose --mode complete or --mode stream.")
        }
        if tts == "none" {
            guard options.live, options.mode == "complete", voice.isEmpty,
                  model == nil, speed == nil, !options.dryRun, options.bargeIn else {
                throw Failure("Use --pipe with --unsafe-live and no speech options.")
            }
            options.pipe = true
            return options
        }
        guard let engine = SpeechEngine.named(tts.isEmpty ? "say" : tts) else {
            throw Failure("Unknown speech engine. Run --list-engines.")
        }
        if options.mode == "stream" && !engine.supportsChunks {
            throw Failure("Only say supports --mode stream.")
        }
        if engine.requiresKey {
            let env = ProcessInfo.processInfo.environment
            if voice.isEmpty { voice = env["ELEVENLABS_VOICE_ID"] ?? "" }
            if !options.dryRun {
                guard env["ELEVENLABS_API_KEY"]?.isEmpty == false else {
                    throw Failure("Set ELEVENLABS_API_KEY for ElevenLabs playback.")
                }
                guard !voice.isEmpty else {
                    throw Failure("Pass --voice VOICE_ID or set ELEVENLABS_VOICE_ID.")
                }
            }
        }
        guard let selection = engine.select(model: model, voice: voice, speed: speed, dryRun: options.dryRun) else {
            throw Failure("Invalid model, voice or speed for \(engine.name). Run --list-engines.")
        }
        options.selection = selection
        return options
    }
}
