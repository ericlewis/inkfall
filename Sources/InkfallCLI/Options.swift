import Foundation

#if SWIFT_PACKAGE
    import InkfallCore
#endif

struct Options {
    static let usage = """
        Usage: ./run.sh --unsafe-live [--pid PID] [--pipe | --tts ENGINE] [options]
               ./run.sh --discover /path/to/Skydive.app
               ./run.sh --stdin [--tts ENGINE] [options]

          --discover APP    Check a Skydive bundle without attaching.
          --unsafe-live     Attach to Skydive. LLDB pauses the app to copy each event.
          --pipe            Write JSON Lines to stdout without speech (also --tts none).
          --study-sentences Measure early fragments silently. Output contains only metrics.
          --stdin           Read JSON Lines from stdin without attaching to Skydive.
          --list-engines [--json]  Show engines, voices and supported options.
          --adapter-dir     Print the folder for drop-in adapters.
          --tts ENGINE      Select an engine by ID. Run --list-engines for IDs.
          --option ID=VALUE Choose an adapter setting. Repeat for other settings.
          --tts voca        Use optional local Voca speech (install with adapters/voca/setup.sh).
          --model ID        Choose a model advertised by the engine.
          --speed RATE      Speaking rate if supported (default 1).
          --tts say         Use macOS speech locally (default).
          --tts elevenlabs  Send completed lines to ElevenLabs using ELEVENLABS_API_KEY.
          --voice NAME      Mac voice name, local voice ID or ElevenLabs voice ID.
          --mode MODE       complete (default) or stream if supported.
          --mode early      Experimental sentences before confirmation (say or --pipe).
                            A draft may change after speech starts.
          --no-barge-in     Finish current and queued speech when a new request arrives.
          --dry-run         Skip playback and API calls. Voca still synthesizes locally.
                            --unsafe-live still attaches.
        """

    var live = false
    var pipe = false
    var study = false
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
        var voice: String?
        var model: String?
        var speed: Double?
        var settings: [String: String] = [:]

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
            case "--study-sentences":
                guard !options.study else { throw Failure("Duplicate --study-sentences.") }
                options.study = true
            case "--service":
                guard !options.service else { throw Failure("Duplicate --service.") }
                options.service = true
            case "--pipe", "--tts":
                guard tts.isEmpty else { throw Failure("Select either --pipe or --tts.") }
                tts = flag == "--pipe" ? "none" : try value(for: flag)
            case "--pid": options.pid = try value(for: flag)
            case "--mode": options.mode = try value(for: flag)
            case "--option":
                let pair = try value(for: flag).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2, !pair[0].isEmpty, !pair[1].isEmpty, settings[String(pair[0])] == nil else {
                    throw Failure("Pass each --option ID=VALUE once.")
                }
                settings[String(pair[0])] = String(pair[1])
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
        if options.service || options.study {
            let flag = options.study ? "--study-sentences" : "--service"
            guard options.live, tts.isEmpty, options.mode.isEmpty, voice == nil,
                model == nil, speed == nil, settings.isEmpty,
                !options.dryRun, options.bargeIn, !(options.study && options.service)
            else {
                throw Failure("Use \(flag) with --unsafe-live and an optional --pid only.")
            }
            return options
        }

        if options.mode.isEmpty { options.mode = "complete" }
        guard ["complete", "stream", "early"].contains(options.mode) else {
            throw Failure("Choose --mode complete, stream or early.")
        }
        if tts == "none" {
            guard options.live, options.mode != "stream", voice == nil,
                model == nil, speed == nil, settings.isEmpty, !options.dryRun, options.bargeIn
            else {
                throw Failure("Use --pipe with --unsafe-live and no speech options.")
            }
            options.pipe = true
            return options
        }
        guard let engine = SpeechEngine.engine(withID: tts.isEmpty ? "say" : tts) else {
            throw Failure("Unknown speech engine. Run --list-engines.")
        }
        if options.mode == "early" && engine != .say {
            throw Failure("Early sentences require the macOS say player or --pipe.")
        }
        if options.mode == "stream" && !engine.supportsChunks {
            throw Failure("\(engine.name) does not support --mode stream.")
        }
        if !options.bargeIn && !engine.supportsBargeIn {
            throw Failure("\(engine.name) does not support barge-in.")
        }
        if options.dryRun && !engine.supportsDryRun {
            throw Failure("\(engine.name) does not support --dry-run.")
        }
        if engine.requiresKey {
            let env = ProcessInfo.processInfo.environment
            if voice == nil { voice = env["ELEVENLABS_VOICE_ID"] }
            if !options.dryRun {
                guard env["ELEVENLABS_API_KEY"]?.isEmpty == false else {
                    throw Failure("Set ELEVENLABS_API_KEY for ElevenLabs playback.")
                }
                guard voice?.isEmpty == false else {
                    throw Failure("Pass --voice VOICE_ID or set ELEVENLABS_VOICE_ID.")
                }
            }
        }
        guard
            let selection = engine.select(
                model: model, voice: voice, speed: speed, settings: settings, dryRun: options.dryRun)
        else {
            throw Failure("Invalid model, voice, speed or option for \(engine.name). Run --list-engines.")
        }
        options.selection = selection
        return options
    }
}
