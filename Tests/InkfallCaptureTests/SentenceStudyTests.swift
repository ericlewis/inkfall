import Foundation
import Testing

@testable import InkfallCaptureCore

private typealias Row = [String: Any]

private final class TrialRun {
    var rows: [Row] = []
    lazy var study = SentenceStudy { [unowned self] data in
        #expect(!data.contains(10))
        let row = try! JSONSerialization.jsonObject(with: data) as! Row
        // No dynamic strings, including hashed text or wire identifiers.
        let strings = [
            "sentence_study_command", "sentence_study_summary", "text1", "other_tool",
            "cancelled", "superseded", "restarted", "unfinished",
        ]
        func verify(_ value: Any) {
            if let object = value as? Row {
                object.values.forEach(verify)
            } else if let text = value as? String {
                #expect(strings.contains(text))
            } else {
                #expect(value is NSNumber || value is NSNull)
            }
        }
        verify(row)
        rows.append(row)
    }

    func delta(_ text: String, _ ms: UInt64, id: String = "private-command") {
        study.observe(["command_id": id, "op": "delta", "append": text], at: ms * 1_000_000)
    }

    func ready(_ text: String, _ ms: UInt64, id: String = "private-command", tool: String = "text1") {
        let command = ["type": "computer.ink", "tool": tool, "text": text]
        study.observe(["command_id": id, "op": "ready", "command": command], at: ms * 1_000_000)
    }

    func result(_ index: Int, _ method: String = "raw") -> Row { rows[index][method] as! Row }
}

@Suite("Sentence Study")
struct SentenceStudyTests {
    @Test func latencyAndAgreement() {
        let run = TrialRun()
        run.study.requestStarted()
        run.delta("text1 white 10,20", 10)
        run.delta(":First line.", 16)
        run.delta(" A private draft.", 21)
        #expect(run.rows.isEmpty)
        run.ready("First line. A later correction.", 96)
        run.ready("Duplicate", 99)
        #expect(run.rows.count == 1)
        let raw = run.result(0)
        let stripped = run.result(0, "after_colon")
        #expect(raw["early"] as? Bool == true && raw["matches"] as? Bool == false)
        #expect(stripped["matches"] as? Bool == true && stripped["lead_ms"] as? Double == 75)
        run.delta("Private draft? Yes.", 100, id: "two")
        run.ready("Private draft? Yes.", 100, id: "two")
        let same = run.result(1)
        #expect(same["matches"] as? Bool == true && same["early"] as? Bool == false)
        #expect(same["lead_ms"] as? Double == 0)
        run.delta("First. Header:Second! More.", 110, id: "three")
        run.ready("First. Header:Second! More.", 135, id: "three")
        run.delta("First. ", 140, id: "four")
        run.ready("First. More.", 155, id: "four")
        run.study.finish()
        run.study.finish()
        #expect(run.rows.count == 5 && run.rows[4]["type"] as? String == "sentence_study_summary")
        let totals = run.result(4)
        #expect(totals["candidates"] as? Int == 4 && totals["same_time"] as? Int == 1)
        #expect(totals["early_matches"] as? Int == 2 && totals["early_corrections"] as? Int == 1)
        #expect(totals["mean_lead_ms"] as? Double == 20 && totals["max_lead_ms"] as? Double == 25)
        let header = run.result(4, "after_colon")
        #expect(header["early_matches"] as? Int == 1 && header["early_corrections"] as? Int == 1)
        #expect(header["mean_lead_ms"] as? Double == 75)
    }

    @Test func punctuationAndBytes() {
        let run = TrialRun()
        run.delta("Dr. Sánchez estimates 3.", 1)
        run.delta("14.\"", 4)
        run.delta(" Next line.", 9)
        run.ready("Dr. Sánchez estimates 3.14.\" Corrected.", 11)
        #expect(run.result(0)["lead_ms"] as? Double == 2 && run.result(0)["matches"] as? Bool == true)
        run.delta("No boundary yet.", 12, id: "two")
        run.ready("No boundary yet.", 30, id: "two")
        #expect(run.result(1)["candidate"] as? Bool == false)
        run.delta("label: Café. ", 50, id: "three")
        run.ready("Café. More.", 60, id: "three")
        #expect(run.result(2, "after_colon")["matches"] as? Bool == false)
        run.delta("label:Café. ", 61, id: "four")
        run.ready("Cafe\u{301}. More.", 63, id: "four")
        #expect(run.result(3, "after_colon")["matches"] as? Bool == false)
        run.delta("再见。", 64, id: "five")
        run.ready("再见。你好！", 65, id: "five")
        #expect(run.result(4)["matches"] as? Bool == true)
        run.study.observe(
            [
                "command_id": "six", "op": "ready", "append": "Invisible. ",
                "command": ["type": "computer.ink", "tool": "text1", "text": "Invisible. "],
            ], at: 70)
        #expect(run.result(5)["candidate"] as? Bool == false)
    }

    @Test func interruptions() {
        let run = TrialRun()
        run.delta("private-header:One. ", 1)
        run.study.requestStarted()
        run.ready("One.", 10)
        #expect(run.rows.count == 1 && run.rows[0]["request"] as? Int == 0)
        run.delta("private-header:Two. ", 20, id: "cancel")
        run.study.observe(["command_id": "cancel", "op": "cancelled"], at: 21_000_000)
        run.ready("Two.", 22, id: "cancel")
        run.delta("private-header:Three. ", 30, id: "not-text")
        run.ready("Three.", 40, id: "not-text", tool: "private-tool")
        #expect(run.result(2)["early"] as? Bool == true && run.result(2)["matches"] is NSNull)
        run.delta("private-header:Four. ", 50, id: "repeated")
        run.study.observe(["command_id": "repeated", "op": "begin", "command_type": "computer.ink"], at: 60_000_000)
        run.study.endSession()
        run.study.requestStarted()
        run.delta("private-header:Five. ", 70)
        run.study.finish()
        #expect(
            run.rows.compactMap { $0["outcome"] as? String } == [
                "superseded", "cancelled", "other_tool", "restarted", "unfinished", "unfinished",
            ])
        #expect(run.rows.compactMap { $0["command"] as? Int } == Array(1...6))
        #expect(run.rows[5]["request"] as? Int == 2 && run.rows[6]["commands"] as? Int == 6)
        for method in ["raw", "after_colon"] {
            let totals = run.result(6, method)
            for key in ["cancelled", "superseded", "early_other_tool", "restarted", "unfinished"] {
                #expect(totals[key] as? Int == 1)
            }
            #expect(totals["mean_lead_ms"] is NSNull && run.result(0, method)["lead_ms"] is NSNull)
        }
    }

    @Test func reconstructed() {
        let run = TrialRun()
        run.study.requestStarted()
        run.study.observe(
            [
                "command_id": "sample", "op": "begin", "command_type": "computer.ink",
                "preview": ["tool": "text1", "text": "The bell ra"],
            ], at: 10_000_000)
        run.study.observe(
            ["command_id": "sample", "op": "delta", "field": "text", "append": "ng. Then "], at: 28_000_000)
        run.study.observe(
            [
                "command_id": "sample", "op": "ready",
                "command": ["type": "computer.ink", "tool": "text1", "text": "The bell rang. Then silence."],
            ], at: 56_000_000)
        let row = run.result(0, "reconstructed")
        #expect(row["lead_ms"] as? Double == 28 && row["matches"] as? Bool == true)
        #expect(row["draft_matches"] as? Bool == true && row["released_matches"] as? Bool == true)
        #expect(run.result(0)["matches"] as? Bool == false)
        run.study.finish()
        #expect(run.result(1, "reconstructed")["early_matches"] as? Int == 1)
    }

    @Test func limits() {
        let run = TrialRun()
        run.delta(String(repeating: "Ω", count: 8192) + ". ", 0)
        run.ready("Truncated.", 1)
        #expect(run.rows[0]["truncated"] as? Bool == true && run.result(0)["candidate"] as? Bool == false)
        run.delta("Too long. ", 2, id: String(repeating: "x", count: 257))
        for n in 0...64 { run.delta("Pending. ", 3, id: "private-\(n)") }
        run.study.requestStarted()
        run.ready("Pending.", 4, id: "private-64")
        run.study.finish()
        let summary = run.rows.last!
        #expect(summary["truncated_commands"] as? Int == 1 && summary["skipped_updates"] as? Int == 2)
        #expect(summary["commands"] as? Int == 65)
    }
}
