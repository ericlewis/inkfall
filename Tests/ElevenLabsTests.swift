import Foundation

// MockElevenLabs substitutes URLProtocol and PCMPlayer. The real adapter runs
// only for dry runs, help and credential validation, with no inherited keys.
@main
enum ElevenLabsTests {
    private static let input = #"""
    not json
    {"type":"assistant_delta","id":"x","text":"Hello\nthere!"}
    {"type":"assistant_response","id":"x","text":"Hello\nthere!"}
    {"type":"assistant_response","id":"x","text":"Hello\nthere!"}
    {"type":"assistant_response","id":"y","text":" "}
    {"type":"assistant_response","id":"z","text":"Café"}
    """#

    @discardableResult
    private static func run(_ binary: String, _ args: [String], body: String = "",
                            expected: Int32 = 0) throws -> (out: String, err: String) {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: ".build/" + binary)
        child.environment = [:]
        child.arguments = args
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        child.standardInput = stdin
        child.standardOutput = stdout
        child.standardError = stderr
        let done = DispatchSemaphore(value: 0)
        child.terminationHandler = { _ in done.signal() }
        try child.run()
        if !body.isEmpty { try stdin.fileHandleForWriting.write(contentsOf: Data(body.utf8)) }
        try stdin.fileHandleForWriting.close()
        if done.wait(timeout: .now() + 5) == .timedOut {
            child.terminate()
            fatalError("\(binary) timed out for \(args)")
        }
        let out = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let err = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        precondition(child.terminationStatus == expected, "\(binary) failed for \(args): \(err)")
        precondition(!out.contains("Hello") && !err.contains("Hello"))
        return (out, err)
    }

    static func main() throws {
        signal(SIGPIPE, SIG_IGN)
        for scenario in ["default", "no-barge-in"] {
            for source in ["typed", "spoken_summary"] {
                let result = try run("MockElevenLabs", [scenario, source])
                precondition(result.out == "passed\n")
            }
        }
        for scenario in ["short", "denied", "wrong-format"] {
            let result = try run("MockElevenLabs", [scenario])
            precondition(result.out == "passed\n")
        }

        let name = "ElevenLabsSpeaker"
        let help = try run(name, ["--help"])
        precondition(help.out.contains("--no-barge-in"))
        let cli = try run("inkfall", ["--stdin", "--tts", "elevenlabs", "--voice", "demo", "--dry-run"],
                          body: input)
        let speaker = try run(name, ["--no-barge-in", "--dry-run"], body: input)
        for result in [cli, speaker] {
            precondition(result.out.isEmpty && result.err.contains("Prepared 2 requests"))
        }
        for args in [[], ["--voice", "demo"], ["--dry-run", "--voice", "../bad"]] {
            try run(name, args, body: input, expected: 2)
        }
        print("ElevenLabs tests passed")
    }
}
