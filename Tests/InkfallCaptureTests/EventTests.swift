import Foundation
import Testing

@testable import InkfallCaptureCore

private typealias Object = [String: Any]

private func ready(_ id: Any = "line", _ text: Any = "Hello", tool: String = "text1") -> Object {
    ["command_id": id, "op": "ready", "command": ["type": "computer.ink", "tool": tool, "text": text] as Object]
}

private func delta(_ id: Any, _ text: String) -> Object {
    [
        "command_id": id, "op": "delta", "append": text, "command_type": "computer.ink",
        "inkPreview": ["tool": "text1"],
    ]
}

private func begin(_ id: Any) -> Object {
    ["command_id": id, "op": "begin", "command_type": "computer.ink"]
}

private func batch(_ updates: Object...) -> Object { ["type": "computer.commands", "updates": updates] }

private func task(_ id: Any, _ source: String = "typed", _ text: Any = "private request") -> Object {
    ["id": id, "source": source, "request": text]
}

private func memory(_ tasks: [Object], _ items: [Object] = []) -> Object {
    ["type": "memory.update", "update": ["upsert_tasks": tasks, "upsert_items": items]]
}

private func rejected(
    _ reason: String? = nil, sourceLocation: SourceLocation = #_sourceLocation, _ body: () throws -> Void
) throws {
    do {
        try body()
        Issue.record("expected validation error", sourceLocation: sourceLocation)
    } catch let error as EventFailure {
        #expect(!error.localizedDescription.contains("private"), sourceLocation: sourceLocation)
        if let reason {
            #expect(error.localizedDescription.contains(reason), sourceLocation: sourceLocation)
        }
    }
}

private final class Fixture {
    var output: [[String: String]] = []
    var logs: [String] = []
    private(set) var processor: EventProcessor!

    init(trace: Bool = false, diagnose: Bool = false, schema: Bool = false, marker: String? = nil, early: Bool = false)
    {
        processor = EventProcessor(
            diagnose: diagnose, schema: schema, marker: marker, trace: trace, early: early,
            emit: {
                [unowned self] data, droppable in
                #expect(!data.contains(10))
                let event = try! JSONDecoder().decode([String: String].self, from: data)
                #expect(droppable == (event["type"] == "assistant_delta" && event["phase"] == nil))
                output.append(event)
            },
            log: { [unowned self] line in
                #expect(!line.contains("\n"))
                logs.append(line)
            })
    }

    func feed(_ event: Object) throws {
        try processor.process(JSONSerialization.data(withJSONObject: event))
    }

    func raw(_ text: String) throws { try processor.process(Data(text.utf8)) }

    func reports(_ prefix: String) -> [Object] {
        logs.filter { $0.hasPrefix(prefix) }.map {
            try! JSONSerialization.jsonObject(with: Data($0.dropFirst(prefix.count).utf8)) as! Object
        }
    }

    var events: [Object] { reports("event trace: ") }
    var updates: [Object] { reports("update trace: ") }
}

private final class UncheckedBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

@Suite("Capture Event Processor")
struct EventTests {
    @Test func validation() throws {
        let f = Fixture(trace: true, diagnose: true, schema: true, marker: "private")
        for event in [
            batch(ready("line", " \n\t")), batch(ready(true)), batch(ready("")), batch(ready(1, false)),
            batch(["op": "unknown", "command_id": 1]), batch(["command_id": 1, "op": "begin"]),
            batch(["op": "delta", "command_id": 1, "append": 9]),
            batch(["op": "ready", "command_id": 1, "command": ["type": "computer.ink"]]),
            ["type": "computer.commands"], ["type": "memory.update", "chunk": true],
            ["type": "memory.update", "update": Object(), "chunk": Object()],
            ["type": "memory.update", "update": ["upsert_tasks": "private"]],
            memory([task(1), task(true)]), memory([task(1, "typed", "  ")]),
            memory([["source": "typed", "request": "private"]]),
        ] as [Object] {
            try rejected { try f.feed(event) }
        }
        try rejected { try f.processor.process(Data([255])) }
        try f.feed(["type": "memory.update", "chunk": Object()])
        try f.feed(["type": "other.event"])
        try f.feed(batch(begin("line"), delta("line", "He")))
        #expect(f.output.isEmpty && f.logs.isEmpty)
        try f.feed(batch(ready()))
        #expect(f.output.map { $0["text"] } == ["He", "Hello"])
        #expect(f.output[0]["id"] == f.output[1]["id"])
        let previous = f.logs
        for malformed in [
            #"[]"#, #"{"type":"a","type":"b"}"#, #"{"type":"a","nested":{"id":3,"\u0069d":4}}"#,
            #"{"type":"bad\nprivate"}"#, #"{"type":"event","x":NaN}"#, #"{"type":"event","x":1e999}"#,
            #"{"type":"event","x":-Infinity}"#, #"{"type":"event","x":012}"#,
            #"{"type":"event","x":"\ud800"}"#, #"{"type":"event",}"#, #"{"type":"event"}{}"#,
            #"{"type":"event","x":[1,]}"#, #"{"type":"event","x":"\"#,
            #"{"type":"computer.commands","updates":[{"op":"delta","command_id":1.0}]}"#,
            #"{"type":"memory.update","update":{"upsert_tasks":[{"id":"\ud800"}]}}"#,
        ] {
            try rejected { try f.raw(malformed) }
        }
        try rejected { try f.feed(batch(ready("second", "private"), ["op": "invalid"])) }
        try rejected { try f.feed(memory([task(42), task(44, "typed", false)])) }
        #expect(f.logs == previous && f.output.count == 2)
        try f.feed(batch(ready("second", "Now valid")))
        #expect(f.output.last?["text"] == "Now valid")

        let gate = EventGate(start: 10)
        try gate.check(129)
        try rejected("seconds") { try gate.check(130) }
        _ = try gate.accept(true)
        try gate.check(999)
        let pending = Fixture()
        for _ in 0..<255 { try pending.feed(batch()) }
        try rejected("messages") { try pending.feed(batch()) }
        for _ in 0..<256 { try f.feed(batch()) }
    }

    @Test func concurrentDeadlineCheck() throws {
        let entered = DispatchSemaphore(value: 0)
        let checked = DispatchSemaphore(value: 0)
        var emitted = false
        let box = UncheckedBox(
            EventProcessor(
                emit: { _, _ in
                    emitted = true
                    entered.signal()
                    #expect(checked.wait(timeout: .now() + 2) == .success, "Deadline check blocked during emission")
                }, log: { _ in }))
        let packet = try JSONSerialization.data(withJSONObject: batch(ready()))

        // Keep the callback on the test thread. The simulated debugger must
        // be able to run even when the test runner has no spare pool workers.
        Thread.detachNewThread {
            guard entered.wait(timeout: .now() + 2) == .success,
                (try? box.value.checkDeadline()) != nil
            else { return }
            checked.signal()
        }
        try box.value.process(packet)
        #expect(emitted)
    }

    @Test func responses() throws {
        let f = Fixture()
        try f.feed(
            batch(
                ready("other", "private", tool: "line"), begin("cancel"), delta("cancel", "private"),
                ["command_id": "cancel", "op": "cancelled"], ready("cancel", "private")))
        try f.feed(batch(begin("line"), delta("line", "First. "), delta("line", "Last")))
        #expect(f.output.isEmpty)
        try f.feed(batch(ready("line", "First. Last"), ready("line", "Duplicate")))
        let first = try #require(f.output.first?["id"])
        #expect(first.hasSuffix("-s0-c1") && first.count == 38)
        #expect(
            f.output == [
                ["type": "assistant_delta", "id": first, "text": "First. "],
                ["type": "assistant_delta", "id": first, "text": "Last"],
                ["type": "assistant_response", "id": first, "text": "First. Last"],
            ])
        try f.feed(batch(delta(77, "Draft"), ready(77, "Revised"), ready("77", "String ID")))
        #expect(f.output.suffix(2).map { $0["text"] } == ["Revised", "String ID"])
        try f.feed(batch(delta("utf", "é"), ready("utf", "e\u{301}")))
        #expect(f.output.count == 6)
        try f.feed(["type": "session.created"])
        try f.feed(batch(ready()))
        #expect(f.output.last?["id"] == first.replacingOccurrences(of: "-s0-", with: "-s1-"))
        let other = Fixture()
        try other.feed(batch(ready()))
        #expect(other.output[0]["id"] != first)
        try other.raw(
            #"{"type":"computer.commands","updates":[{"command_id":"a","op":"ready","command":{"type":"computer.ink","tool":"text1","text":"\ud83c\udf0e\n\"hello\""}}]}"#
        )
        #expect(other.output.last?["text"] == "🌎\n\"hello\"")
    }

    @Test func earlySentences() throws {
        func preview(_ text: String, tool: String = "text1") -> Object {
            var update = begin("a")
            update["preview"] = ["text": text, "tool": tool, "type": "computer.ink"]
            return update
        }
        func append(_ text: String, field: String = "text") -> Object {
            ["op": "delta", "command_id": "a", "field": field, "append": text]
        }
        let f = Fixture(early: true)
        try f.feed(batch(preview("Unconfirmed. More")))
        #expect(f.output.isEmpty)
        try f.feed(["type": "session.created"])
        try f.feed(memory([task(1)]))
        try f.feed(batch(preview("The parcel scre")))
        try f.feed(batch(append("amed. First. The ticket cost 3.")))
        #expect(f.output.compactMap { $0["text"] } == ["The parcel screamed.", " First."])
        try f.feed(batch(append("14 dollars. Next")))
        #expect(f.output.last?["text"] == " The ticket cost 3.14 dollars.")
        let line = "The parcel screamed. First. The ticket cost 3.14 dollars. Next stop."
        try f.feed(batch(ready("a", line), ready("a", line)))
        #expect(f.output.count == 5 && f.output.last?["text"] == line)
        #expect(Set(f.output.dropFirst().compactMap { $0["id"] }).count == 1)
        #expect(f.output[1]["phase"] == "provisional")

        let corrected = Fixture(early: true)
        try corrected.feed(memory([task(1)]))
        try corrected.feed(batch(preview("First. More")))
        try corrected.feed(batch(ready("a", "Changed.")))
        #expect(
            corrected.output.map { $0["type"]! } == [
                "request_started", "assistant_delta", "assistant_cancelled", "assistant_response",
            ])
        #expect(corrected.output[1]["id"] == corrected.output[2]["id"])
        #expect(corrected.output[3]["id"] != corrected.output[2]["id"])

        let guarded = Fixture(early: true)
        try guarded.feed(memory([task(1)]))
        try guarded.feed(batch(preview("Skip. Me", tool: "shape"), append("Extra. Words")))
        try guarded.feed(batch(preview("Ignore"), append(" this. Draft", field: "color")))
        try rejected { try guarded.feed(batch(preview("Secret. Draft"), ["op": "bad", "command_id": "b"])) }
        #expect(guarded.output.count == 1)
        try guarded.feed(batch(preview("Same. Packet"), ready("a", "Same. Packet")))
        #expect(guarded.output.count == 2 && guarded.output.last?["type"] == "assistant_response")
        let stop = Fixture(early: true)
        try stop.feed(memory([task(1)]))
        try stop.feed(batch(preview("Cancel. Me")))
        try stop.feed(batch(["op": "cancelled", "command_id": "a"], ready("a", "Late")))
        #expect(stop.output.last?["type"] == "assistant_cancelled" && stop.output.count == 3)
        let interrupt = Fixture(early: true)
        try interrupt.feed(memory([task(1)]))
        try interrupt.feed(batch(preview("Old. Data")))
        try interrupt.feed(memory([task(2)]))
        try interrupt.feed(batch(ready("a", "Old. Data"), ready("b", "New")))
        #expect(interrupt.output.compactMap { $0["text"] } == ["Old.", "New"])
        let normal = Fixture()
        try normal.feed(memory([task(1)]))
        try normal.feed(batch(preview("Draft. More"), append(" material. ")))
        #expect(normal.output.count == 1)
    }

    @Test func boundaries() throws {
        let f = Fixture()
        let typed = task("private-id")
        let spoken = task(32, "spoken_summary")
        try f.feed(memory([task("private-id", "unknown"), ["id": 32]]))
        try f.feed(batch(begin("old"), delta("old", "Old")))
        try f.feed(memory([typed, typed, spoken]))
        try f.feed(batch(ready("old", "Old"), begin("new")))
        try f.feed(memory([task("private-id", "typed", "revised"), spoken]))
        try f.feed(batch(ready("new", "New")))
        let prefix = try #require(f.output.first?["id"]).prefix(32)
        #expect(
            f.output == [
                ["type": "request_started", "id": "\(prefix)-s0-q1", "source": "typed"],
                ["type": "request_started", "id": "\(prefix)-s0-q2", "source": "spoken_summary"],
                ["type": "assistant_response", "id": "\(prefix)-s0-c1", "text": "New"],
            ])
        try f.feed(["type": "session.created"])
        try f.feed(memory([spoken, task("32")]))
        #expect(f.output.suffix(2).map { $0["id"] } == ["\(prefix)-s1-q1", "\(prefix)-s1-q2"])
        try f.raw(
            #"{"type":"memory.update","update":{"upsert_tasks":[{"id":99999999999999999999,"source":"typed","request":"a"},{"id":99999999999999999998,"source":"typed","request":"b"}]}}"#
        )
        #expect(f.output.last?["id"] == "\(prefix)-s1-q4")
    }

    @Test func commandTraces() throws {
        let f = Fixture(trace: true)
        let id = "private-command-id"
        try f.feed(memory([task(1)]))
        try f.feed(batch(begin(id), delta(id, "Secret "), delta(id, "Ω"), ready(id, "Secret Ω continues")))
        try f.feed(batch(delta("next", "Old draft"), ready("next", "New answer")))
        try f.feed(
            batch(
                delta("syntax", "text1 white 24 10,20:Secret "), delta("syntax", "reply"),
                ready("syntax", "Secret reply complete")))
        let traces = f.updates
        #expect(traces.count == 9)
        let fragment = traces[2]
        let final = traces[3]
        #expect(fragment["op"] as? String == "delta" && fragment["command_type"] as? String == "computer.ink")
        #expect(fragment["ink_preview_tool"] as? String == "text1")
        #expect(fragment["append_chars"] as? Int == 1 && fragment["append_bytes"] as? Int == 2)
        #expect(fragment["ready_text_chars"] is NSNull)
        #expect(fragment["id_token"] as? Int == final["id_token"] as? Int)
        #expect(final["ready_tool"] as? String == "text1")
        #expect(final["ready_text_chars"] as? Int == 18 && final["ready_text_bytes"] as? Int == 19)
        #expect(final["prior_append_count"] as? Int == 2 && final["prior_append_chars"] as? Int == 8)
        #expect(final["prior_append_prefix_of_ready"] as? Bool == true)
        #expect(final["prior_append_equals_ready"] as? Bool == false)
        #expect(traces[5]["prior_append_prefix_of_ready"] as? Bool == false)
        #expect(traces[8]["prior_has_colon"] as? Bool == true)
        #expect(traces[8]["prior_after_colon_chars"] as? Int == 12)
        #expect(traces[8]["prior_after_colon_prefix_of_ready"] as? Bool == true)
        let times = traces.map { $0["monotonic_ns"] as! UInt64 }
        #expect((times.first ?? 0) > 0 && times == times.sorted())
        #expect(!f.logs.contains { $0.contains("Secret") || $0.contains("private") })
    }

    @Test func requestTraces() throws {
        let f = Fixture(trace: true)
        try f.feed(batch(ready()))
        try f.feed(["type": "private-event-type"])
        try f.feed(["type": "input.accepted", "submission_id": "private-submission-id"])
        try f.feed(["type": "input.accepted"])
        let first = task(1, "typed", "private long-story prompt")
        try f.feed(memory([first]))
        try f.feed(memory([first]))
        try f.feed(
            memory(
                [task(2, "spoken_summary", "private steer")],
                [
                    ["kind": "user_text", "text": "private steer"], ["kind": "private-kind", "text": "private item"],
                ]))
        try f.feed(["type": "session.closed", "reason": "private"])
        let events = f.events
        #expect(events.count == 6 && events[0]["has_submission_id"] as? Bool == true)
        #expect(events[1]["has_submission_id"] as? Bool == false)
        #expect(events[4]["upsert_items"] as? Int == 2 && events[4]["tasks_with_request"] as? Int == 1)
        #expect(events[4]["upsert_item_kinds"] as? [String: Int] == ["user_text": 1, "other": 1])
        #expect(events[4]["upsert_task_kinds"] as? [String: Int] == ["missing": 1])
        let records = events.compactMap { $0["requests"] as? [Object] }.flatMap { $0 }
        #expect(records.map { $0["status"] as? String } == ["new", "seen", "new", "seen"])
        #expect(records.map { $0["token"] as? Int } == [1, 1, 2, 2])
        #expect(records[0]["chars"] as? Int == 25 && records[0]["source"] as? String == "typed")
        #expect(
            records[2]["source"] as? String == "spoken_summary" && records[3]["field"] as? String == "item.user_text")
        let times = ([f.updates[0]] + events).map { $0["monotonic_ns"] as! UInt64 }
        #expect(times == times.sorted())
        try f.feed(memory((0..<65).map { task($0, "typed", "private-\($0)") }))
        #expect(f.events.last?["unreported_requests"] as? Int == 1)
        try f.feed(memory([task(99, "private-source"), first]))
        let overflow = try #require(f.events.last?["requests"] as? [Object])
        #expect(overflow[0]["token"] is NSNull && overflow[0]["source"] as? String == "other")
        #expect(overflow[0]["status"] as? String == "overflow" && overflow[1]["token"] as? Int == 1)
        try f.feed(["type": "session.created"])
        try f.feed(memory([["id": 0, "request": "private"], task(1, "typed", String(repeating: "x", count: 4097))]))
        let reset = try #require(f.events.last?["requests"] as? [Object])
        #expect(reset[0]["token"] as? Int == 1 && reset[0]["source"] as? String == "missing")
        #expect(reset[1]["status"] as? String == "overflow")
        #expect(!f.logs.contains { $0.contains("private") })
    }

    @Test func boundedDiagnostics() throws {
        let f = Fixture(trace: true)
        try f.feed(memory([task(1)]))
        for index in 1..<EventProcessor.traceLimit { try f.feed(batch(delta(index, "secret"))) }
        #expect(!f.processor.traceTruncated)
        try f.feed(["type": "session.created"])
        try f.feed(batch(ready()))
        #expect(f.processor.traceTruncated && f.logs.count == EventProcessor.traceLimit + 1)
        #expect(f.output.last?["text"] == "Hello")

        let m = Fixture(diagnose: true, schema: true, marker: "private")
        try m.feed(batch(ready("private-id", "private text")))
        try m.feed(batch(ready("second", "unrelated")))
        #expect(m.logs.filter { $0.hasPrefix("event type:") }.count == 1)
        #expect(m.logs.filter { $0.hasPrefix("computer.commands keys:") }.count == 1)
        #expect(m.logs.contains { $0.contains("updates[0].command.text") })
        #expect(m.logs.contains { $0.hasPrefix("marker command sequence:") })
        #expect(!m.logs.contains { $0.contains("private") })
        for index in 0..<1024 { try m.feed(batch(begin(index))) }
        try m.feed(batch(ready(1023, "private text")))
        let sequence = try #require(m.logs.last { $0.hasPrefix("marker command sequence:") })
        let history = try #require(
            JSONSerialization.jsonObject(with: Data(sequence.dropFirst("marker command sequence: ".count).utf8))
                as? [Object]
        )
        #expect(history.count == 2 && history.first?["id_token"] as? Int == 2)
    }
}
