import Foundation

// This observer never contributes text to the speech stream. It retains only
// bounded prefixes until the command is resolved or the request changes.
final class SentenceStudy {
    private struct Candidate {
        var bytes: [UInt8] = []
        var observed: UInt64?
        private var hasWord = false
        private var pendingEnd = false

        // A chunk boundary alone cannot tell "3." from the start of "3.14".
        // Wait for whitespace after ASCII punctuation, including closing quotes.
        mutating func accept(_ scalar: Unicode.Scalar, at nanos: UInt64) {
            guard observed == nil else { return }
            if pendingEnd && scalar.properties.isWhitespace {
                observed = nanos
                return
            }
            if scalar.properties.isAlphabetic { hasWord = true }
            switch scalar {
            case "。", "！", "？":
                if hasWord { observed = nanos }
            case "!", "?": pendingEnd = hasWord
            case ".": pendingEnd = hasWord && endsSentence()
            case "\"", "'", "”", "’", ")", "]": break
            default: pendingEnd = false
            }
            bytes.append(contentsOf: scalar.utf8)
        }

        private func endsSentence() -> Bool {
            let tail = String(decoding: bytes.suffix(32), as: UTF8.self)
            guard let token = tail.split(whereSeparator: { $0.isWhitespace || ":“\"(".contains($0) }).last,
                  token.last?.isLetter == true || token.last?.isNumber == true else {
                return false
            }
            if token.contains("."), token.split(separator: ".").allSatisfy({ $0.count == 1 && $0.first?.isLetter == true }) {
                return false
            }
            if token.count == 1 && token.first?.isUppercase == true { return false }
            return !["mr", "mrs", "ms", "dr", "prof", "sr", "jr", "etc", "vs"].contains(token.lowercased())
        }
    }

    private final class Trial {
        let number: Int
        var raw = Candidate()
        var afterColon = Candidate()
        var truncated = false
        private var colon = false
        private var size = 0

        init(_ number: Int) { self.number = number }

        func append(_ fragment: String, at nanos: UInt64) {
            guard !truncated else { return }
            for scalar in fragment.unicodeScalars {
                if raw.observed != nil && afterColon.observed != nil { break }
                size += scalar.utf8.count
                guard size <= 16 * 1024 else { truncated = true; break }
                raw.accept(scalar, at: nanos)
                if colon { afterColon.accept(scalar, at: nanos) }
                else if scalar == ":" { colon = true }
            }
        }
    }

    private enum Outcome: String {
        case text1, otherTool = "other_tool", cancelled, superseded, restarted, unfinished
    }

    private struct Metrics {
        var counts: [String: Int] = [
            "candidates": 0, "early_matches": 0, "early_corrections": 0, "early_other_tool": 0,
            "same_time": 0, "cancelled": 0, "superseded": 0, "restarted": 0, "unfinished": 0
        ]
        var sum = 0.0
        var maximum = 0.0

        mutating func measure(_ candidate: Candidate, outcome: Outcome, text: String?, ready: UInt64?) -> EventObject {
            var result: EventObject = ["candidate": candidate.observed != nil, "early": NSNull(),
                                       "matches": NSNull(), "lead_ms": NSNull()]
            guard let start = candidate.observed else { return result }
            counts["candidates", default: 0] += 1
            guard let ready else {
                counts[outcome.rawValue, default: 0] += 1
                return result
            }
            let lead = Double(max(ready, start) - start) / 1_000_000
            let matches = text.map { $0.utf8.starts(with: candidate.bytes) }
            result["early"] = ready > start
            result["lead_ms"] = lead
            if let matches { result["matches"] = matches }
            if ready <= start { counts["same_time", default: 0] += 1 }
            else if outcome == .otherTool { counts["early_other_tool", default: 0] += 1 }
            else if matches == true {
                counts["early_matches", default: 0] += 1
                sum += lead
                maximum = max(maximum, lead)
            } else { counts["early_corrections", default: 0] += 1 }
            return result
        }

        var summary: EventObject {
            let n = counts["early_matches", default: 0]
            var result: EventObject = counts
            result["mean_lead_ms"] = (n > 0 ? sum / Double(n) : nil) as Any
            result["max_lead_ms"] = (n > 0 ? maximum : nil) as Any
            return result
        }
    }

    private let emit: (Data) -> Void
    private var active: [EventID: Trial] = [:]
    private var closed = Set<EventID>()
    private var raw = Metrics()
    private var afterColon = Metrics()
    private var outcomes: [String: Int] = [:]
    private var request = 0
    private var requests = 0
    private var commands = 0
    private var truncated = 0
    private var skipped = 0
    private var finished = false

    init(emit: @escaping (Data) -> Void) { self.emit = emit }

    func observe(_ update: EventObject, at nanos: UInt64) {
        guard !finished, let id = EventID(update["command_id"]), let op = update["op"] as? String,
              !closed.contains(id) else { return }
        if op == "begin", let previous = active.removeValue(forKey: id) { record(previous, .restarted) }
        if active[id] == nil {
            // Bound retained identifiers as well as text. Never measure a later
            // fragment as the start of a command skipped under load.
            let idSize: Int
            switch id {
            case .text(let bytes): idSize = bytes.count
            case .integer(let digits): idSize = digits.utf8.count
            }
            guard idSize <= 256, active.count + closed.count < 4096 else { skipped += 1; return }
            guard active.count < 64 else { skipped += 1; closed.insert(id); return }
            commands += 1
            active[id] = Trial(commands)
        }
        guard let trial = active[id] else { return }
        if op == "begin" || op == "delta" {
            if let fragment = update["append"] as? String { trial.append(fragment, at: nanos) }
            return
        }
        active.removeValue(forKey: id)
        closed.insert(id)
        if op == "cancelled" { record(trial, .cancelled); return }
        let command = update["command"] as? EventObject
        if command?["type"] as? String == "computer.ink", command?["tool"] as? String == "text1",
           let text = command?["text"] as? String {
            record(trial, .text1, text: text, ready: nanos)
        } else {
            record(trial, .otherTool, ready: nanos)
        }
    }

    private func record(_ trial: Trial, _ outcome: Outcome, text: String? = nil, ready: UInt64? = nil) {
        outcomes[outcome.rawValue, default: 0] += 1
        if trial.truncated { truncated += 1 }
        report(["type": "sentence_study_command", "command": trial.number, "request": request,
                "outcome": outcome.rawValue, "truncated": trial.truncated,
                "raw": raw.measure(trial.raw, outcome: outcome, text: text, ready: ready),
                "after_colon": afterColon.measure(trial.afterColon, outcome: outcome, text: text, ready: ready)])
    }

    private func discard(_ reason: Outcome) {
        for trial in active.values.sorted(by: { $0.number < $1.number }) { record(trial, reason) }
        closed.formUnion(active.keys)
        active.removeAll()
    }

    func requestStarted() {
        guard !finished else { return }
        discard(.superseded)
        requests += 1
        request = requests
    }

    func endSession() {
        discard(.unfinished)
        closed.removeAll()
        request = 0
    }

    func finish() {
        guard !finished else { return }
        finished = true
        endSession()
        report(["type": "sentence_study_summary", "requests": requests, "commands": commands,
                "outcomes": outcomes, "truncated_commands": truncated, "skipped_updates": skipped,
                "raw": raw.summary, "after_colon": afterColon.summary])
    }

    private func report(_ metadata: EventObject) {
        if let data = try? JSONSerialization.data(withJSONObject: metadata) { emit(data) }
    }
}
