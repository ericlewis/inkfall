import Foundation

// Reuse production discovery and state handling without attaching to Skydive.
@main
enum MeterStudy {
    static func main() {
        do {
            guard CommandLine.arguments.count == 3 else { throw DiscoveryError("Run check.sh [Skydive.app]") }
            let exe = URL(fileURLWithPath: CommandLine.arguments[1])
                .appendingPathComponent("Contents/MacOS/Skydive").resolvingSymlinksInPath()
            let plan = try CapturePlan.discover(executable: exe)
            guard plan.meter != nil else { throw DiscoveryError("No verified orb meter. Use request-based barge-in.") }
            print("Verified Skydive image \(plan.appUUID). One orb update and speaking store.")
            guard CommandLine.arguments[2] != "--inspect" else { return }
            let trace = try String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8)
            let bits = trace.split(separator: "\n").compactMap { line -> Int? in
                let fields = line.split(whereSeparator: \.isWhitespace)
                guard fields.count == 3, fields[0] == "w8", fields[1] == "=",
                      fields[2].hasPrefix("0x") else { return nil }
                return Int(fields[2].dropFirst(2), radix: 16)
            }
            guard bits == [1, 0, 0, 1, 1, 0, 1, 0], trace.contains("exited with status = 0") else {
                throw DiscoveryError("Unexpected synthetic state trace.")
            }
            var window = VoiceWindow()
            window.select(1)
            precondition(window.sample(bits[0] == 1, at: 0) == nil && !window.active)
            window.select(2)
            let times: [UInt64] = [0, 450, 510, 535, 550, 1100, 1320]
            for (bit, ms) in zip(bits.dropFirst(), times) {
                precondition(window.sample(bit == 1, at: ms * 1_000_000) == nil)
            }
            window.select(3)
            precondition(window.sample(false, at: 124_000_000) == nil)
            precondition(window.sample(true, at: 192_000_000) == nil && !window.active)
            precondition(window.sample(true, at: 390_000_000) == nil)
            // Real transition times (ms) from a silent study. Confirmation
            // reads and player lifetimes are synthetic, as no audio ran.
            let intervals: [(UInt64, UInt64, UInt64, UInt64)] = [
                (4, 22, 29_600, 31_130), (5, 31_130, 32_855, 33_913),
            ]
            for (id, low, onset, end) in intervals {
                window.select(id)
                precondition(window.sample(false, at: low * 1_000_000) == nil)
                precondition(window.sample(false, at: (onset - 500) * 1_000_000) == nil)
                precondition(window.sample(true, at: onset * 1_000_000) == nil)
                precondition(onset + 90 < end)
                precondition(window.sample(true, at: (onset + 90) * 1_000_000) == id)
                precondition(window.sample(true, at: (end - 1) * 1_000_000) == nil)
                precondition(window.sample(false, at: end * 1_000_000) == nil)
            }
            print("Synthetic samples, a false stop and two recorded intervals passed. No live attachment or playback.")
        } catch {
            fputs("Meter study: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
