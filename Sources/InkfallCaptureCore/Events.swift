import Foundation

struct EventFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

typealias EventObject = [String: Any]

// Foundation's JSON object decoders discard duplicate keys before validation.
// Parse containers here and let Foundation unescape individual strings. Preserve
// integer IDs exactly, including ones beyond the range of a machine integer.
private struct WireJSON {
    struct Integer { let digits: String }
    private let bytes: [UInt8]
    private var offset = 0
    private let malformed = EventFailure("invalid UTF-8 or JSON")

    init(_ data: Data) { bytes = Array(data) }

    mutating func decode() throws -> EventObject {
        let value = try read(depth: 0)
        space()
        guard offset == bytes.count else { throw malformed }
        guard let event = value as? EventObject else { throw EventFailure("invalid event envelope") }
        return event
    }

    private mutating func space() {
        while offset < bytes.count {
            switch bytes[offset] {
            case 9, 10, 13, 32: offset += 1
            default: return
            }
        }
    }

    private mutating func take(_ character: Unicode.Scalar) -> Bool {
        guard offset < bytes.count, bytes[offset] == UInt8(ascii: character) else { return false }
        offset += 1
        return true
    }

    private mutating func string() throws -> String {
        let start = offset
        guard take("\"") else { throw malformed }
        var escaped = false
        while offset < bytes.count {
            if take("\"") {
                let text =
                    escaped
                    ? try? JSONDecoder().decode(String.self, from: Data(bytes[start..<offset]))
                    : String(bytes: bytes[(start + 1)..<(offset - 1)], encoding: .utf8)
                guard let text else { throw malformed }
                return text
            }
            guard bytes[offset] >= 32 else { throw malformed }
            if take("\\") { escaped = true }
            offset += 1
        }
        throw malformed
    }

    private mutating func read(depth: Int) throws -> Any {
        space()
        guard depth <= 128, offset < bytes.count else { throw malformed }
        if take("{") {
            var object: EventObject = [:]
            space()
            if take("}") { return object }
            repeat {
                space()
                let key = try string()
                guard object[key] == nil else { throw EventFailure("duplicate JSON fields") }
                space()
                guard take(":") else { throw malformed }
                object[key] = try read(depth: depth + 1)
                space()
            } while take(",")
            guard take("}") else { throw malformed }
            return object
        }
        if take("[") {
            var array: [Any] = []
            space()
            if take("]") { return array }
            repeat {
                array.append(try read(depth: depth + 1))
                space()
            } while take(",")
            guard take("]") else { throw malformed }
            return array
        }
        if bytes[offset] == UInt8(ascii: "\"") { return try string() }
        let start = offset
        while offset < bytes.count, !" \t\r\n,]}".utf8.contains(bytes[offset]) {
            offset += 1
        }
        let token = String(decoding: bytes[start..<offset], as: UTF8.self)
        switch token {
        case "null": return NSNull()
        case "true": return true
        case "false": return false
        case "NaN", "Infinity", "-Infinity": throw EventFailure("non-finite JSON number")
        default:
            guard token.wholeMatch(of: #/-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?/#) != nil else {
                throw malformed
            }
            if !token.contains(where: { ".eE".contains($0) }) {
                return Integer(digits: token == "-0" ? "0" : token)
            }
            guard let value = Double(token), value.isFinite else { throw EventFailure("non-finite JSON number") }
            return value
        }
    }
}

func eventName(_ value: Any?) -> String? {
    guard let text = value as? String, text.wholeMatch(of: #/[A-Za-z_][A-Za-z0-9_.-]{0,63}/#) != nil else {
        return nil
    }
    return text
}

func eventText(_ value: Any?) -> String? {
    guard let text = value as? String,
        text.unicodeScalars.contains(where: {
            !$0.properties.isWhitespace && !(28...31).contains($0.value)
        })
    else { return nil }
    return text
}

enum EventID: Hashable {
    case integer(String)
    case text(Data)

    init?(_ value: Any?) {
        if let number = value as? WireJSON.Integer {
            self = .integer(number.digits)
        } else if let text = eventText(value) {
            self = .text(Data(text.utf8))
        } else {
            return nil
        }
    }
}

// The debugger can check the deadline while the FIFO worker decodes a packet.
// Neither parsing nor callbacks run under this lock.
final class EventGate {
    private let lock = NSLock()
    private let deadline: TimeInterval
    private var remaining = 256
    private var confirmed = false
    var verified: Bool { lock.withLock { confirmed } }

    init(start: TimeInterval = ProcessInfo.processInfo.systemUptime) { deadline = start + 120 }

    func check(_ now: TimeInterval = ProcessInfo.processInfo.systemUptime) throws {
        try lock.withLock {
            guard confirmed || now < deadline else { throw EventFailure("no compatible events within 120 seconds") }
        }
    }

    enum Result { case pending, first, verified }

    func accept(_ compatible: Bool) throws -> Result {
        try lock.withLock {
            if confirmed { return .verified }
            if compatible {
                confirmed = true
                return .first
            }
            remaining -= 1
            guard remaining > 0 else { throw EventFailure("no compatible events in 256 messages") }
            return .pending
        }
    }
}

private func validateCommands(_ updates: [EventObject]) throws -> Bool {
    var recognized = false
    for update in updates {
        guard EventID(update["command_id"]) != nil else { throw EventFailure("invalid command ID") }
        if let append = update["append"], !(append is String) { throw EventFailure("invalid append") }
        switch update["op"] as? String {
        case "begin":
            guard eventName(update["command_type"]) != nil else { throw EventFailure("missing command type") }
        case "delta", "cancelled": break
        case "ready":
            guard let command = update["command"] as? EventObject, let type = eventName(command["type"]) else {
                throw EventFailure("invalid ready command")
            }
            guard type == "computer.ink" else { continue }
            guard let tool = eventName(command["tool"]) else { throw EventFailure("missing ink tool") }
            if tool == "text1" {
                guard eventText(command["text"]) != nil else { throw EventFailure("invalid text1 payload") }
                recognized = true
            }
        default: throw EventFailure("unknown command operation")
        }
    }
    return recognized
}

private func validateMemory(_ event: EventObject) throws -> [EventObject] {
    if let chunk = event["chunk"], event["update"] == nil {
        guard chunk is EventObject else { throw EventFailure("invalid memory chunk") }
        return []
    }
    guard let update = event["update"] as? EventObject, event["chunk"] == nil else {
        throw EventFailure("invalid memory update")
    }
    guard let records = (update["upsert_tasks"] ?? []) as? [EventObject] else {
        throw EventFailure("invalid task list")
    }
    return try records.filter { task in
        guard EventID(task["id"]) != nil else { throw EventFailure("invalid task ID") }
        guard let source = task["source"] as? String, ["typed", "spoken_summary"].contains(source) else {
            return false
        }
        guard eventText(task["request"]) != nil else { throw EventFailure("invalid task request") }
        return true
    }
}

final class EventProcessor {
    static let traceLimit = 512
    var traceTruncated: Bool { diagnostics.truncated }
    private let gate = EventGate()
    var verified: Bool { gate.verified }
    private let diagnostics: EventTrace
    private let study: SentenceStudy?
    private let early: Bool
    private let emit: (Data, Bool) -> Void
    private let log: (String) -> Void
    private let runID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    private var session = 0
    private var commandCount = 0
    private var tasks = Set<EventID>()
    private final class Line {
        var fragments = [String]()
        var draft: SentenceDraft?
        var id: String?
    }
    private var active: [EventID: Line] = [:]
    private var completed = Set<EventID>()

    init(
        diagnose: Bool = false, schema: Bool = false, marker: String? = nil, trace: Bool = false,
        study: Bool = false, early: Bool = false,
        emit: @escaping (Data, Bool) -> Void, log: @escaping (String) -> Void
    ) {
        self.emit = emit
        self.log = log
        self.study = study ? SentenceStudy { emit($0, false) } : nil
        self.early = early && !study
        diagnostics = EventTrace(diagnose: diagnose, schema: schema, marker: marker, trace: trace, log: log)
    }

    func checkDeadline() throws { try gate.check() }

    func finish() {
        study?.finish()
        for line in active.values { try? retract(line) }
        active.removeAll()
    }

    func process(_ payload: Data, at nanos: UInt64 = DispatchTime.now().uptimeNanoseconds) throws {
        try checkDeadline()
        var json = WireJSON(payload)
        let event = try json.decode()
        guard let eventType = eventName(event["type"]) else { throw EventFailure("invalid event envelope") }
        var updates: [EventObject] = []
        var requests: [EventObject] = []
        var compatible = false
        if eventType == "computer.commands" {
            guard let batch = event["updates"] as? [EventObject] else { throw EventFailure("missing command updates") }
            compatible = try validateCommands(batch)
            updates = batch
        } else if eventType == "memory.update" {
            requests = try validateMemory(event)
            compatible = !requests.isEmpty
        }

        // No partial command, diagnosis or speech from a rejected batch.
        let validation = try gate.accept(compatible)
        if eventType == "session.created" || eventType == "session.closed" {
            for line in active.values { try retract(line) }
            active.removeAll()
        }
        if eventType == "session.created" {
            session += 1
            commandCount = 0
            tasks.removeAll()
            completed.removeAll()
        }
        // Never assemble speech or log event fields during a study.
        if let study {
            if eventType == "session.created" || eventType == "session.closed" { study.endSession() }
            for task in requests {
                if let id = EventID(task["id"]), tasks.insert(id).inserted { study.requestStarted() }
            }
            for update in updates { study.observe(update, at: nanos, confirmed: validation != .pending) }
            return
        }
        if validation != .pending {
            if validation == .first { log("inkfall: runtime event format verified") }
            diagnostics.observe(event, eventType: eventType, updates: updates, session: session)
        }
        for task in requests {
            guard let id = EventID(task["id"]), tasks.insert(id).inserted,
                let source = task["source"] as? String
            else { continue }
            completed.formUnion(active.keys)
            active.removeAll()
            try send(["type": "request_started", "id": "\(runID)-s\(session)-q\(tasks.count)", "source": source])
        }
        // A completion or cancellation in this batch is already known.
        // Never speculate on the same command in that case.
        let terminal =
            early
            ? Set(
                updates.compactMap { update -> EventID? in
                    let op = update["op"] as? String
                    return op == "ready" || op == "cancelled" ? EventID(update["command_id"]) : nil
                }) : []
        for update in updates {
            guard let key = EventID(update["command_id"]), !completed.contains(key) else { continue }
            try assemble(
                update, key: key, at: nanos,
                speculate: early && validation != .pending && !terminal.contains(key))
        }
    }

    private func nextID() -> String {
        commandCount += 1
        return "\(runID)-s\(session)-c\(commandCount)"
    }

    private func retract(_ line: Line?) throws {
        if let id = line?.id { try send(["type": "assistant_cancelled", "id": id]) }
    }

    private func assemble(_ update: EventObject, key: EventID, at nanos: UInt64, speculate: Bool) throws {
        let op = update["op"] as? String
        if op == "cancelled" {
            try retract(active.removeValue(forKey: key))
            completed.insert(key)
            return
        }
        if op == "begin" { try retract(active.removeValue(forKey: key)) }
        let line = active[key] ?? Line()
        active[key] = line
        if !early, let append = update["append"] as? String, !append.isEmpty { line.fragments.append(append) }
        if speculate {
            if SentenceDraft.accepts(update) { line.draft = SentenceDraft() }
            if let draft = line.draft {
                for piece in draft.consume(update, at: nanos) {
                    let id = line.id ?? nextID()
                    line.id = id
                    try send(["type": "assistant_delta", "phase": "provisional", "id": id, "text": piece])
                }
            }
        }
        guard op == "ready" else { return }
        active.removeValue(forKey: key)
        guard let command = update["command"] as? EventObject,
            command["type"] as? String == "computer.ink", command["tool"] as? String == "text1",
            let text = command["text"] as? String
        else { return try retract(line) }
        completed.insert(key)
        if let draft = line.draft, !text.utf8.starts(with: draft.released.utf8) {
            try retract(line)
            line.id = nil  // The corrected text is a new utterance.
        }
        let id = line.id ?? nextID()
        let fragments = line.fragments
        if !fragments.isEmpty, text.utf8.starts(with: fragments.joined().utf8) {
            for fragment in fragments {
                try send(["type": "assistant_delta", "id": id, "text": fragment])
            }
        }
        try send(["type": "assistant_response", "id": id, "text": text])
    }

    private func send(_ event: [String: String]) throws {
        guard let data = try? JSONSerialization.data(withJSONObject: event, options: .withoutEscapingSlashes) else {
            throw EventFailure("could not encode response")
        }
        // Dropping one provisional sentence would make the next one look
        // like the start of the line and cause the final text to repeat.
        emit(data, event["type"] == "assistant_delta" && event["phase"] == nil)
    }
}
