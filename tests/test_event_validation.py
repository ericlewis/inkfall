"""Runtime checks run in the ordered worker after LLDB resumes."""

import io
import json
from pathlib import Path
import queue
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from event_validation import EventValidator, InvalidStream
import inkfall


def wire(event):
    return json.dumps(event).encode()


def batch(*updates):
    return wire({"type": "computer.commands", "updates": updates})


def ready(text="Hello"):
    return {"command_id": "line", "op": "ready",
            "command": {"type": "computer.ink", "tool": "text1", "text": text}}


class RuntimeTests(unittest.TestCase):
    def setUp(self):
        self.validator = EventValidator()
        state = patch.multiple(inkfall, _validator=self.validator,
                               _responses=inkfall.ResponseAssembler("test"),
                               _output=queue.Queue(), _trace_output=queue.Queue(),
                               _invalid_stream=None, _stop=False)
        state.start()
        self.addCleanup(state.stop)

    def test_mid_session_reply_keeps_pending_fragments_and_skips_unrelated_events(self):
        with patch.object(inkfall, "_diagnose", True), patch("sys.stderr", new_callable=io.StringIO) as err:
            inkfall._process_event_bytes(wire({"type": "other.event"}))
            inkfall._process_event_bytes(batch({"op": "begin", "command_id": "line",
                                                "command_type": "computer.ink"}))
            inkfall._process_event_bytes(batch({"op": "delta", "command_id": "line", "append": "He"}))
            self.assertFalse(self.validator.confirmed)
            self.assertTrue(inkfall._output.empty())
            self.assertFalse(err.getvalue())
        inkfall._process_event_bytes(batch(ready()))
        self.assertTrue(self.validator.confirmed)
        self.assertEqual(inkfall._output.get_nowait(), {
            "type": "assistant_delta", "id": "test-s0-c1", "text": "He"})
        self.assertEqual(inkfall._output.get_nowait(), {
            "type": "assistant_response", "id": "test-s0-c1", "text": "Hello"})

    def test_registration_is_validated_without_forwarding_prompt_or_id(self):
        task = {"id": 1234, "source": "spoken_summary", "request": "private"}
        inkfall._process_event_bytes(wire({"type": "memory.update", "update": {"upsert_tasks": [task]}}))
        self.assertTrue(self.validator.confirmed)
        self.assertEqual(inkfall._output.get_nowait(),
                         {"type": "request_started", "id": "test-s0-q1", "source": "spoken_summary"})
        with self.assertRaises(InvalidStream):
            inkfall._process_event_bytes(wire({"type": "memory.update", "update": {
                "upsert_tasks": [dict(task, id=42), dict(task, request=True)]}}))
        self.assertTrue(inkfall._output.empty())

    def test_rejects_invalid_data_even_after_confirmation(self):
        self.validator.decode(batch(ready()))
        for payload in (b'[]', b'\xff', b'{"type":"bad\\nprivate"}', b'{"type":"a","type":"b"}',
                        b'{"type":"unrelated","item":NaN}', b'{"type":"computer.commands"}',
                        batch(dict(ready(), command_id=True)), batch(dict(ready(), command_id="")),
                        batch(dict(ready(), op="unknown")), batch(ready(False)), batch(ready("\ud800")),
                        batch({"op": "delta", "command_id": 1, "append": 9}),
                        batch({"op": "ready", "command_id": 1, "command": {"type": "computer.ink"}})):
            with self.subTest(payload=payload), self.assertRaises(InvalidStream):
                self.validator.decode(payload)

    def test_empty_or_invalid_strings_cannot_confirm_the_stream(self):
        task = {"id": 43, "source": "typed", "request": "\ud800"}
        for payload in (batch(ready("  \t")), batch(dict(ready(), command_id="\ud800")),
                        wire({"type": "memory.update", "update": {"upsert_tasks": [task]}})):
            with self.subTest(payload=payload), self.assertRaises(InvalidStream):
                inkfall._process_event_bytes(payload)
            self.assertFalse(self.validator.confirmed)
            self.assertTrue(inkfall._output.empty())

    def test_read_failure_stops_worker_before_later_output(self):
        packets = queue.Queue()
        packets.put((None, "ValueError"))
        packets.put((batch(ready()), None))
        packets.put(None)
        with patch.object(inkfall, "_raw_events", packets):
            inkfall._process_raw_events()
        self.assertTrue(inkfall._stop)
        self.assertEqual(inkfall._invalid_stream, "unreadable event")
        self.assertTrue(inkfall._output.empty())

    def test_time_and_message_limits_only_apply_before_confirmation(self):
        with patch("event_validation.time.monotonic", return_value=self.validator.deadline):
            with self.assertRaisesRegex(InvalidStream, "seconds"):
                self.validator.check_deadline()
        self.validator.remaining = 2
        self.validator.decode(wire({"type": "session.created"}))
        with self.assertRaisesRegex(InvalidStream, "messages"):
            self.validator.decode(batch())
        valid = EventValidator()
        valid.decode(batch(ready()))
        with patch("event_validation.time.monotonic", return_value=valid.deadline + 1):
            valid.decode(batch(ready()))


if __name__ == "__main__":
    unittest.main()
