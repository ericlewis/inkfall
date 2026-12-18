#!/usr/bin/python3
"""Check that diagnostic traces are bounded and contain no private values."""

import json
import queue
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import inkfall as monitor


class UpdateTraceTests(unittest.TestCase):
    def setUp(self):
        self.original_queue = monitor._trace_output
        self.original_count = monitor._trace_count
        self.original_truncated = monitor._trace_truncated
        self.original_dropped = monitor._trace_dropped
        self.original_stop = monitor._stop
        self.original_fragments = monitor._trace_fragments.copy()
        self.original_requests = monitor._trace_requests.copy()
        monitor._trace_output = queue.Queue(maxsize=monitor.TRACE_LIMIT)
        monitor._trace_count = 0
        monitor._trace_truncated = False
        monitor._trace_dropped = 0
        monitor._stop = False
        monitor._id_tokens.clear()
        monitor._trace_fragments.clear()
        monitor._trace_requests.clear()

    def tearDown(self):
        monitor._trace_output = self.original_queue
        monitor._trace_count = self.original_count
        monitor._trace_truncated = self.original_truncated
        monitor._trace_dropped = self.original_dropped
        monitor._stop = self.original_stop
        monitor._id_tokens.clear()
        monitor._trace_fragments = self.original_fragments
        monitor._trace_requests = self.original_requests

    def test_trace_reports_lengths_and_tools_without_text_or_raw_id(self):
        monitor._queue_trace({
            "command_id": "private-command-id",
            "op": "delta",
            "command_type": "computer.ink",
            "inkPreview": {"tool": "text1"},
            "append": "Secret Ω",
        })
        line = monitor._trace_output.get_nowait()
        self.assertNotIn("Secret", line)
        self.assertNotIn("private-command-id", line)
        metadata = json.loads(line.removeprefix("update trace: "))
        self.assertEqual(metadata["op"], "delta")
        self.assertEqual(metadata["command_type"], "computer.ink")
        self.assertEqual(metadata["ink_preview_tool"], "text1")
        self.assertEqual(metadata["append_chars"], 8)
        self.assertEqual(metadata["append_bytes"], 9)
        self.assertIsNone(metadata["ready_text_chars"])
        self.assertGreater(metadata["monotonic_ns"], 0)

        monitor._queue_trace({
            "command_id": "private-command-id",
            "op": "ready",
            "command": {"type": "computer.ink", "tool": "text1", "text": "Secret Ω"},
        })
        line = monitor._trace_output.get_nowait()
        self.assertNotIn("Secret", line)
        self.assertNotIn("private-command-id", line)
        ready = json.loads(line.removeprefix("update trace: "))
        self.assertEqual(ready["id_token"], metadata["id_token"])
        self.assertEqual(ready["ready_tool"], "text1")
        self.assertEqual(ready["ready_text_chars"], 8)
        self.assertEqual(ready["ready_text_bytes"], 9)
        self.assertGreaterEqual(ready["monotonic_ns"], metadata["monotonic_ns"])

    def test_ready_trace_checks_prior_append_prefix_without_text(self):
        monitor._queue_trace({"command_id": "private-reply-id", "op": "begin"})
        monitor._trace_output.get_nowait()
        monitor._queue_trace({"command_id": "private-reply-id", "op": "delta",
                              "append": "First "})
        monitor._trace_output.get_nowait()
        monitor._queue_trace({"command_id": "private-reply-id", "op": "delta",
                              "append": "Ω"})
        monitor._trace_output.get_nowait()
        monitor._queue_trace({
            "command_id": "private-reply-id",
            "op": "ready",
            "command": {"type": "computer.ink", "tool": "text1", "text": "First Ω continues"},
        })
        line = monitor._trace_output.get_nowait()
        self.assertNotIn("First", line)
        self.assertNotIn("private-reply-id", line)
        metadata = json.loads(line.removeprefix("update trace: "))
        self.assertEqual(metadata["prior_append_count"], 2)
        self.assertEqual(metadata["prior_append_chars"], 7)
        self.assertTrue(metadata["prior_append_prefix_of_ready"])
        self.assertFalse(metadata["prior_append_equals_ready"])

        monitor._queue_trace({"command_id": "second-reply-id", "op": "delta",
                              "append": "Old draft"})
        monitor._trace_output.get_nowait()
        monitor._queue_trace({
            "command_id": "second-reply-id",
            "op": "ready",
            "command": {"type": "computer.ink", "tool": "text1", "text": "New answer"},
        })
        metadata = json.loads(monitor._trace_output.get_nowait().removeprefix("update trace: "))
        self.assertFalse(metadata["prior_append_prefix_of_ready"])

    def test_trace_stops_at_fixed_limit(self):
        monitor._trace_count = monitor.TRACE_LIMIT
        monitor._queue_trace({"command_id": "other", "op": "delta", "append": "Secret"})
        self.assertTrue(monitor._trace_truncated)
        self.assertTrue(monitor._trace_output.empty())

    def test_trace_checks_text_after_command_colon_without_logging_it(self):
        monitor._queue_trace({"command_id": "syntax", "op": "begin"})
        monitor._trace_output.get_nowait()
        monitor._queue_trace({"command_id": "syntax", "op": "delta",
                              "append": "text1 white 24 10,20:Secret "})
        monitor._trace_output.get_nowait()
        monitor._queue_trace({"command_id": "syntax", "op": "delta",
                              "append": "reply"})
        monitor._trace_output.get_nowait()
        monitor._queue_trace({"command_id": "syntax", "op": "ready",
                              "command": {"type": "computer.ink", "tool": "text1",
                                          "text": "Secret reply complete"}})
        line = monitor._trace_output.get_nowait()
        self.assertNotIn("Secret", line)
        result = json.loads(line.removeprefix("update trace: "))
        self.assertFalse(result["prior_append_prefix_of_ready"])
        self.assertTrue(result["prior_has_colon"])
        self.assertTrue(result["prior_after_colon_prefix_of_ready"])
        self.assertEqual(result["prior_after_colon_chars"], len("Secret reply"))

    def test_request_boundaries_share_trace_order_without_private_values(self):
        monitor._queue_trace({"command_id": "private-command-id", "op": "begin"})
        monitor._queue_event_trace({
            "type": "input.accepted",
            "submission_id": "private-submission-id",
            "client_event_id": "private-client-id",
            "delivery": "private-delivery-value",
        })
        monitor._queue_event_trace({
            "type": "memory.update",
            "update": {
                "upsert_items": [
                    {"kind": "user_text", "id": "private-item-id", "text": "private user text"},
                    {"kind": "private-kind-value", "text": "private item text"},
                ],
                "upsert_tasks": [
                    {"kind": "private-task-kind", "request": "private task request",
                     "id": "private-task-id"},
                ],
            },
        })
        monitor._queue_event_trace({"type": "session.closed", "reason": "private reason"})
        lines = [monitor._trace_output.get_nowait() for _ in range(4)]
        self.assertTrue(lines[0].startswith("update trace: "))
        self.assertTrue(all(line.startswith("event trace: ") for line in lines[1:]))
        self.assertEqual(monitor._trace_count, 4)
        received = json.loads(lines[1].removeprefix("event trace: "))
        memory = json.loads(lines[2].removeprefix("event trace: "))
        closed = json.loads(lines[3].removeprefix("event trace: "))
        self.assertEqual(received["event_type"], "input.accepted")
        self.assertTrue(received["has_submission_id"])
        self.assertEqual(memory["upsert_items"], 2)
        self.assertEqual(memory["upsert_item_kinds"], {"user_text": 1, "other": 1})
        self.assertEqual(memory["upsert_tasks"], 1)
        self.assertEqual(memory["upsert_task_kinds"], {"other": 1})
        self.assertEqual(memory["tasks_with_request"], 1)
        self.assertEqual(closed["event_type"], "session.closed")
        self.assertLessEqual(json.loads(lines[0].removeprefix("update trace: "))["monotonic_ns"],
                             received["monotonic_ns"])
        self.assertLessEqual(received["monotonic_ns"], memory["monotonic_ns"])
        self.assertLessEqual(memory["monotonic_ns"], closed["monotonic_ns"])
        rendered = "\n".join(lines)
        for private in ("private-command-id", "private-submission-id", "private-client-id",
                        "private-delivery-value", "private-item-id", "private user text",
                        "private-kind-value", "private item text", "private-task-kind",
                        "private task request", "private-task-id", "private reason"):
            self.assertNotIn(private, rendered)

    def test_event_trace_is_filtered_and_bounded(self):
        monitor._queue_event_trace({"type": "private-event-type", "text": "private text"})
        self.assertTrue(monitor._trace_output.empty())
        monitor._queue_event_trace({"type": "input.accepted", "event_id": "private-id"})
        received = json.loads(monitor._trace_output.get_nowait().removeprefix("event trace: "))
        self.assertFalse(received["has_submission_id"])
        monitor._trace_count = monitor.TRACE_LIMIT
        monitor._queue_event_trace({"type": "session.created", "id": "private-id"})
        self.assertTrue(monitor._trace_truncated)
        self.assertTrue(monitor._trace_output.empty())

    def test_request_tokens_distinguish_repeated_task_from_spoken_steer(self):
        first = {"type": "memory.update", "update": {"upsert_tasks": [
            {"request": "private long-story prompt", "source": "typed"}]}}
        repeated = {"type": "memory.update", "update": {"upsert_tasks": [
            {"request": "private long-story prompt", "source": "typed"}]}}
        steer = {"type": "memory.update", "update": {
            "upsert_tasks": [{"request": "private shorter-story steer",
                              "source": "spoken_summary"}],
            "upsert_items": [{"kind": "user_text", "text": "private shorter-story steer"},
                             {"kind": "assistant_text", "text": "private assistant text"}],
        }}
        for event in (first, repeated, steer):
            monitor._queue_event_trace(event)
        lines = [monitor._trace_output.get_nowait() for _ in range(3)]
        requests = [json.loads(line.removeprefix("event trace: "))["requests"]
                    for line in lines]
        self.assertEqual(requests[0], [{"field": "task.request", "chars": 25,
                                        "source": "typed", "token": 1, "status": "new"}])
        self.assertEqual(requests[1][0]["token"], 1)
        self.assertEqual(requests[1][0]["status"], "seen")
        self.assertEqual([item["status"] for item in requests[2]], ["new", "seen"])
        self.assertEqual([item["token"] for item in requests[2]], [2, 2])
        self.assertEqual(requests[2][0]["source"], "spoken_summary")
        self.assertEqual([item["field"] for item in requests[2]],
                         ["task.request", "item.user_text"])
        for private in ("private long-story prompt", "private shorter-story steer",
                        "private assistant text"):
            self.assertNotIn(private, "\n".join(lines))

    def test_request_token_overflow_is_unclassified_and_resets_on_session(self):
        monitor._trace_requests.update({"prompt-{}".format(index): index + 1
                                        for index in range(monitor.TRACE_REQUEST_LIMIT)})
        monitor._queue_event_trace({"type": "memory.update", "update": {
            "upsert_tasks": [{"request": "private new prompt", "source": "private source"},
                             {"request": "prompt-0", "source": "typed"}]}})
        line = monitor._trace_output.get_nowait()
        requests = json.loads(line.removeprefix("event trace: "))["requests"]
        self.assertEqual(requests[0]["status"], "overflow")
        self.assertIsNone(requests[0]["token"])
        self.assertEqual(requests[0]["source"], "other")
        self.assertEqual(requests[1]["status"], "seen")
        self.assertEqual(requests[1]["token"], 1)
        self.assertEqual(len(monitor._trace_requests), monitor.TRACE_REQUEST_LIMIT)
        self.assertNotIn("private new prompt", line)
        self.assertNotIn("private source", line)

        monitor._queue_event_trace({"type": "session.created"})
        monitor._trace_output.get_nowait()
        monitor._queue_event_trace({"type": "memory.update", "update": {
            "upsert_tasks": [{"request": "private new prompt"}]}})
        requests = json.loads(monitor._trace_output.get_nowait().removeprefix(
            "event trace: "))["requests"]
        self.assertEqual(requests[0]["status"], "new")
        self.assertEqual(requests[0]["token"], 1)
        self.assertEqual(requests[0]["source"], "missing")


if __name__ == "__main__":
    unittest.main()
