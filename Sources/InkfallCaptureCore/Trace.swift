import Foundation

// Only metadata crosses the diagnostic boundary. Never interpolate raw event
// values, identifiers or parser errors into a log line.
final class EventTrace {
    private let diagnose: Bool
    private let schema: Bool
    private let marker: String?
    private let trace: Bool
    private let log: (String) -> Void
    private var seenTypes = Set<String>()
    private var reportedCommands = false
    private var tokens: [EventID: Int] = [:]
    private var history: [EventObject] = []
    private var fragments: [EventID: [String]] = [:]
    private var requests: [Data: Int] = [:]
    private var count = 0
    private(set) var truncated = false

    init(diagnose: Bool, schema: Bool, marker: String?, trace: Bool, log: @escaping (String) -> Void) {
        self.diagnose = diagnose
        self.schema = schema
        self.marker = marker == "" ? nil : marker
        self.trace = trace
        self.log = log
    }

    private func json(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }

    private func resetTokens() {
        tokens.removeAll()
        history.removeAll()
        fragments.removeAll()
    }

    private func token(_ id: EventID) -> Int {
        if let assigned = tokens[id] { return assigned }
        if tokens.count >= 1024 { resetTokens() }
        let assigned = tokens.count + 1
        tokens[id] = assigned
        return assigned
    }

    private func reserve() -> Bool {
        guard count < EventProcessor.traceLimit else {
            truncated = true
            return false
        }
        count += 1
        return true
    }

    func observe(_ event: EventObject, eventType: String, updates: [EventObject], session: Int) {
        if diagnose && seenTypes.insert(eventType).inserted { log("event type: \(eventType)") }
        if eventType == "session.created" {
            resetTokens()
            requests.removeAll()
        }
        if trace,
            ["session.created", "session.closed", "input.accepted", "memory.update", "annotations.clear"]
                .contains(eventType), reserve()
        {
            var summary: EventObject = [
                "session": session, "monotonic_ns": DispatchTime.now().uptimeNanoseconds, "event_type": eventType,
                "has_submission_id": (eventType == "input.accepted" ? event["submission_id"] != nil : nil) as Any,
            ]
            if eventType == "memory.update" { describeMemory(event["update"] as? EventObject ?? [:], in: &summary) }
            log("event trace: " + json(summary))
        }
        if marker != nil {
            for update in updates {
                guard let id = EventID(update["command_id"]) else { continue }
                var entry = metadata(update)
                entry["id_token"] = token(id)
                entry["append_length"] = (update["append"] as? String)?.unicodeScalars.count as Any
                let command = update["command"] as? EventObject
                entry["text_length"] = (command?["text"] as? String)?.unicodeScalars.count as Any
                if history.count >= 512 { history.removeFirst() }
                history.append(entry)
            }
        }
        if trace {
            for update in updates {
                guard reserve() else { break }
                traceCommand(update, session: session)
            }
        }
        if marker != nil || (schema && !reportedCommands && eventType == "computer.commands") {
            inspect(event, eventType: eventType, updates: updates)
        }
    }

    private func traceCommand(_ update: EventObject, session: Int) {
        guard let id = EventID(update["command_id"]) else { return }
        let observed = DispatchTime.now().uptimeNanoseconds
        let idToken = token(id)
        let op = update["op"] as? String
        let command = update["command"] as? EventObject
        let preview = (update["preview"] ?? update["inkPreview"]) as? EventObject
        let append = update["append"] as? String
        let text = op == "ready" ? command?["text"] as? String : nil
        let commandType = eventName(update["command_type"]) ?? eventName(command?["type"])
        if op == "begin" { fragments[id] = [] }
        let prior = fragments[id] ?? []
        let joined = text != nil && !prior.isEmpty ? prior.joined() : nil
        let suffix = joined.flatMap { value in
            value.firstIndex(of: ":").map { String(value[value.index(after: $0)...]) }
        }
        func prefix(_ value: String?) -> Bool? {
            guard let text, let value else { return nil }
            return text.utf8.starts(with: value.utf8)
        }
        let summary: EventObject = [
            "session": session, "id_token": idToken, "monotonic_ns": observed,
            "op": eventName(op) as Any,
            "command_type": commandType as Any,
            "ink_preview_tool": eventName(preview?["tool"]) as Any,
            "ready_tool": (op == "ready" ? eventName(command?["tool"]) : nil) as Any,
            "append_chars": append?.unicodeScalars.count as Any, "append_bytes": append?.utf8.count as Any,
            "ready_text_chars": text?.unicodeScalars.count as Any, "ready_text_bytes": text?.utf8.count as Any,
            "prior_append_count": text.map { _ in prior.count } as Any,
            "prior_append_chars": joined?.unicodeScalars.count as Any,
            "prior_append_prefix_of_ready": prefix(joined) as Any,
            "prior_append_equals_ready": joined.map { $0.utf8.elementsEqual((text ?? "").utf8) } as Any,
            "last_append_prefix_of_ready": prefix(prior.last) as Any,
            "prior_has_colon": joined.map { _ in suffix != nil } as Any,
            "prior_after_colon_chars": suffix?.unicodeScalars.count as Any,
            "prior_after_colon_prefix_of_ready": prefix(suffix) as Any,
        ]
        log("update trace: " + json(summary))
        if op == "delta", let append { fragments[id, default: []].append(append) }
        if op == "ready" || op == "cancelled" { fragments.removeValue(forKey: id) }
    }

    private func kinds(_ records: [Any]) -> [String: Int] {
        var result: [String: Int] = [:]
        for record in records {
            let value = (record as? EventObject)?["kind"]
            switch value as? String {
            case "user_text": result["user_text", default: 0] += 1
            case "assistant_text": result["assistant_text", default: 0] += 1
            default: result[value == nil || value is NSNull ? "missing" : "other", default: 0] += 1
            }
        }
        return result
    }

    private func describeMemory(_ update: EventObject, in summary: inout EventObject) {
        let tasks = update["upsert_tasks"] as? [EventObject] ?? []
        let items = update["upsert_items"] as? [Any] ?? []
        summary["upsert_items"] = items.count
        summary["upsert_item_kinds"] = kinds(items)
        summary["upsert_tasks"] = tasks.count
        summary["upsert_task_kinds"] = kinds(tasks)
        summary["tasks_with_request"] = tasks.filter { $0["request"] != nil }.count
        var records: [EventObject] = []
        var skipped = 0
        func record(_ text: String?, task: EventObject? = nil) {
            guard let text else { return }
            guard records.count < 64 else {
                skipped += 1
                return
            }
            let length = text.unicodeScalars.count
            var data: EventObject = ["field": task == nil ? "item.user_text" : "task.request", "chars": length]
            if let task {
                let source = task["source"]
                if let name = source as? String, ["typed", "spoken_summary"].contains(name) {
                    data["source"] = name
                } else {
                    data["source"] = source == nil || source is NSNull ? "missing" : "other"
                }
            }
            let key = Data(text.utf8)
            if let id = requests[key] {
                data["token"] = id
                data["status"] = "seen"
            } else if length > 4096 || requests.count >= 64 {
                data["token"] = NSNull()
                data["status"] = "overflow"
            } else {
                let id = requests.count + 1
                requests[key] = id
                data["token"] = id
                data["status"] = "new"
            }
            records.append(data)
        }
        for task in tasks { record(eventText(task["request"]), task: task) }
        for case let item as EventObject in items where item["kind"] as? String == "user_text" {
            record(eventText(item["text"]))
        }
        summary["requests"] = records
        summary["unreported_requests"] = skipped
    }

    private func metadata(_ update: EventObject) -> EventObject {
        let command = update["command"] as? EventObject
        return [
            "op": eventName(update["op"]) as Any,
            "command_type": eventName(command?["type"]) as Any, "tool": eventName(command?["tool"]) as Any,
        ]
    }

    private func inspect(_ event: EventObject, eventType: String, updates: [EventObject]) {
        var matches: [String] = []
        var types: [[String: String]] = []
        func field(_ name: String) -> String { eventName(name) ?? "<other-key>" }
        func walk(_ value: Any, path: String, depth: Int) {
            guard depth <= 20 else { return }
            if let object = value as? EventObject {
                for name in object.keys.sorted() {
                    guard let child = object[name] else { continue }
                    let childPath = path.isEmpty ? field(name) : path + "." + field(name)
                    if ["type", "command_type", "kind", "op"].contains(name), let value = eventName(child) {
                        types.append(["path": childPath, "value": value])
                    }
                    walk(child, path: childPath, depth: depth + 1)
                }
            } else if let array = value as? [Any] {
                for (index, child) in array.enumerated() {
                    walk(child, path: "\(path)[\(index)]", depth: depth + 1)
                }
            } else if let marker, let text = value as? String, text.range(of: marker, options: .literal) != nil {
                matches.append(path)
            }
        }
        walk(event, path: "", depth: 0)
        if !matches.isEmpty {
            log("marker paths in \(eventType): " + json(matches))
            for (index, update) in updates.enumerated()
            where matches.contains(where: { $0.hasPrefix("updates[\(index)].") }) {
                var details = metadata(update)
                details["index"] = index
                details["has_update_id"] = update["id"] != nil
                details["has_command_id"] = update["command_id"] != nil
                log("marker command metadata: " + json(details))
                if let id = EventID(update["command_id"]) {
                    let idToken = token(id)
                    log("marker command sequence: " + json(history.filter { $0["id_token"] as? Int == idToken }))
                }
            }
        }
        if schema && eventType == "computer.commands" && !reportedCommands {
            reportedCommands = true
            let keys = Set(updates.flatMap { $0.keys.map(field) }).sorted()
            let commands = updates.compactMap { $0["command"] as? EventObject }
            let commandKeys = Set(commands.flatMap { $0.keys.map(field) }).sorted()
            log("computer.commands keys: " + json(event.keys.map(field).sorted()))
            log("computer.commands update keys: \(json(keys)) command keys: \(json(commandKeys))")
            log("computer.commands nested types: " + json(types))
        }
    }
}
