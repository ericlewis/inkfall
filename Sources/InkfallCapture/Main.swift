import Foundation
import InkfallCaptureCore
import InkfallCaptureLLDB

@main
enum InkfallCapture {
    static let usage = """
        Usage: InkfallCapture --discover /path/to/Skydive.app
               InkfallCapture --unsafe-live [--pid PID] --study-sentences
               InkfallCapture --unsafe-live [--pid PID] [--early-sentences] [--diagnose] [--diagnose-schema]
                              [--trace-updates] [--marker PHRASE]

        Live capture attaches LLDB and can pause or freeze Skydive.
        Study mode outputs metrics only. Diagnostics go to stderr.
        """

    static func main() {
        signal(SIGPIPE, SIG_IGN)
        let args = Array(CommandLine.arguments.dropFirst())
        if args.contains("-h") || args.contains("--help") {
            print(usage)
            return
        }
        do {
            if args.count == 2, args[0] == "--discover", !args[1].isEmpty, !args[1].hasPrefix("--") {
                let file = URL(fileURLWithPath: args[1]).resolvingSymlinksInPath()
                    .appendingPathComponent("Contents/MacOS/Skydive")
                let plan = try CapturePlan.discover(executable: file)
                try FileHandle.standardOutput.write(contentsOf: plan.report() + [10])
                return
            }
            var options = CaptureOptions()
            var arguments = args[...]
            var live = false
            var selected: Int32?
            while let flag = arguments.popFirst() {
                switch flag {
                case "--unsafe-live" where !live: live = true
                case "--pid" where selected == nil:
                    guard let raw = arguments.popFirst(), let pid = Int32(raw), pid > 0,
                        String(pid) == raw
                    else { invalidArguments() }
                    selected = pid
                case "--study-sentences" where !options.study: options.study = true
                case "--early-sentences" where !options.early: options.early = true
                case "--voice-control" where options.voiceControl == nil:
                    // Private menu service input only. No meter on public
                    // JSONL, the CLI speaker pipe or diagnostic captures.
                    var info = stat()
                    guard fstat(STDIN_FILENO, &info) == 0, info.st_mode & S_IFMT == S_IFIFO else { invalidArguments() }
                    options.voiceControl = STDIN_FILENO
                case "--diagnose": options.diagnose = true
                case "--diagnose-schema": options.schema = true
                case "--trace-updates": options.trace = true
                case "--marker":
                    guard let value = arguments.popFirst(), !value.hasPrefix("--"), !value.isEmpty
                    else { invalidArguments() }
                    options.marker = value
                default: invalidArguments()
                }
            }
            guard
                options.voiceControl == nil
                    || (!options.study && !options.early && !options.diagnose && !options.schema && !options.trace
                        && options.marker == nil)
            else { invalidArguments() }
            guard live,
                !options.study
                    || (!options.early && !options.diagnose && !options.schema && !options.trace
                        && options.marker == nil)
            else { invalidArguments() }
            try capture(selected, options: options)
        } catch {
            var diagnostic = pollfd(fd: STDERR_FILENO, events: Int16(POLLOUT), revents: 0)
            if poll(&diagnostic, 1, 100) == 1 {
                fputs("inkfall: \(error.localizedDescription)\n", stderr)
            }
            exit(1)
        }
    }

    private static func invalidArguments() -> Never {
        fputs(usage + "\n", stderr)
        exit(2)
    }

    private static func capture(_ selected: Int32?, options: CaptureOptions) throws {
        let pipeline = Pipeline(options: options)
        let sources = [SIGTERM, SIGINT, SIGHUP, SIGUSR1].map { number in
            signal(number, { _ in })
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler {
                if number == SIGUSR1 {
                    pipeline.fail("watchdog detected a stalled debugger")
                } else {
                    pipeline.cancel()
                }
            }
            source.resume()
            return source
        }
        defer { sources.forEach { $0.cancel() } }

        let pid = try selected ?? skydivePID()
        let plan = try CapturePlan.discover(executable: executablePath(pid: pid))
        if pipeline.shouldStop { return }
        if options.diagnose {
            pipeline.log(
                "inkfall: getter +0x\(String(plan.getterOffset, radix: 16)), receive return +0x\(String(plan.callerOffset, radix: 16))"
            )
        }
        do { try DebugSession(pipeline: pipeline).run(pid: pid, plan: plan) } catch {
            pipeline.fail(error.localizedDescription)
        }
        try pipeline.finish()
    }
}
