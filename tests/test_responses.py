#!/usr/bin/python3
"""Protocol and TTS chunking checks using synthetic command events."""

import queue as queue_module
import json
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from skydivemon import ResponseAssembler
from speak import SpeechInput, SpeechQueue
import skydivemon as capture
import speak as speaker


def update(command_id, op, **fields):
    return {"type": "computer.commands", "updates": [
        {"command_id": command_id, "op": op, **fields}
    ]}


class ResponseAssemblerTests(unittest.TestCase):
    def test_complete_text1_response_and_duplicate_ready(self):
        assembler = ResponseAssembler()
        ready = update("reply-1", "ready", command={
            "type": "computer.ink", "tool": "text1", "text": "Hello again."
        })
        self.assertEqual(assembler.feed(ready), [{
            "type": "assistant_response", "id": "s0-c1", "text": "Hello again."
        }])
        self.assertEqual(assembler.feed(ready), [])

    def test_unrelated_and_cancelled_commands_are_silent(self):
        assembler = ResponseAssembler()
        self.assertEqual(assembler.feed(update("other", "ready", command={
            "type": "computer.ink", "tool": "line", "text": "Do not speak"
        })), [])
        self.assertEqual(assembler.feed(update("cancel", "begin", command_type="computer.ink")), [])
        self.assertEqual(assembler.feed(update("cancel", "delta", append="Do not speak")), [])
        self.assertEqual(assembler.feed(update("cancel", "cancelled")), [])
        self.assertEqual(assembler.feed(update("cancel", "ready", command={
            "type": "computer.ink", "tool": "text1", "text": "Do not speak"
        })), [])

    def test_buffered_fragments_release_only_after_verified_ready(self):
        assembler = ResponseAssembler()
        assembler.feed(update("reply-2", "begin", command_type="computer.ink",
                              preview={"type": "computer.ink"}))
        self.assertEqual(assembler.feed(update("reply-2", "delta", append="First sentence. ")), [])
        self.assertEqual(assembler.feed(update("reply-2", "delta", append="Last part")), [])
        self.assertEqual(assembler.feed(update("reply-2", "ready", command={
            "type": "computer.ink", "tool": "text1", "text": "First sentence. Last part"
        })), [
            {"type": "assistant_delta", "id": "s0-c1", "text": "First sentence. "},
            {"type": "assistant_delta", "id": "s0-c1", "text": "Last part"},
            {"type": "assistant_response", "id": "s0-c1", "text": "First sentence. Last part"},
        ])

    def test_mismatched_fragments_keep_final_response_only(self):
        assembler = ResponseAssembler()
        assembler.feed(update("reply-3", "delta", append="Old draft"))
        self.assertEqual(assembler.feed(update("reply-3", "ready", command={
            "type": "computer.ink", "tool": "text1", "text": "New answer"
        })), [{"type": "assistant_response", "id": "s0-c1", "text": "New answer"}])

    def test_session_restarts_id_namespace(self):
        assembler = ResponseAssembler()
        ready = update("same-id", "ready", command={
            "type": "computer.ink", "tool": "text1", "text": "One"
        })
        self.assertEqual(assembler.feed(ready)[0]["id"], "s0-c1")
        assembler.feed({"type": "session.created"})
        self.assertEqual(assembler.feed(ready)[0]["id"], "s1-c1")


class SpeechInputTests(unittest.TestCase):
    def test_complete_mode_speaks_final_once(self):
        queue = SpeechQueue()
        consumer = SpeechInput("complete", queue)
        consumer.feed({"type": "assistant_delta", "id": "a", "text": "Hello. "})
        consumer.feed({"type": "assistant_response", "id": "a", "text": "Hello. World."})
        consumer.feed({"type": "assistant_response", "id": "a", "text": "Hello. World."})
        self.assertEqual(list(queue.items), [("Hello. World.", True)])

    def test_stream_mode_speaks_sentences_then_final_remainder(self):
        queue = SpeechQueue()
        consumer = SpeechInput("stream", queue)
        consumer.feed({"type": "assistant_delta", "id": "a", "text": "Hello. "})
        consumer.feed({"type": "assistant_delta", "id": "a", "text": "Last par"})
        consumer.feed({"type": "assistant_delta", "id": "a", "text": "t"})
        consumer.feed({"type": "assistant_response", "id": "a", "text": "Hello. Last part"})
        self.assertEqual(list(queue.items), [("Hello.", False), ("Last part", True)])

    def test_saturated_queue_keeps_final(self):
        queue = SpeechQueue(limit=2)
        queue.put("one.", final=False)
        self.assertFalse(queue.put("two.", final=False))
        self.assertTrue(queue.put("Full final", final=True))
        self.assertEqual(list(queue.items), [("one.", False), ("Full final", True)])
        self.assertEqual(queue.dropped_chunks, 1)

    def test_dropped_stream_sentence_is_recovered_by_final(self):
        queue = SpeechQueue(limit=2)
        consumer = SpeechInput("stream", queue)
        consumer.feed({"type": "assistant_delta", "id": "a", "text": "One. "})
        consumer.feed({"type": "assistant_delta", "id": "a", "text": "Two. "})
        consumer.feed({"type": "assistant_response", "id": "a", "text": "One. Two. "})
        self.assertEqual(list(queue.items), [("One.", False), ("Two.", True)])


class OutputFailureTests(unittest.TestCase):
    def test_capture_writer_failure_requests_detach(self):
        class BadOutput:
            def write(self, text):
                raise OSError("output unavailable")

            def flush(self):
                pass

        prior_output = capture._output
        prior_stop = capture._stop
        prior_broken = capture._output_broken
        try:
            capture._output = queue_module.Queue()
            capture._stop = False
            capture._output_broken = False
            capture._output.put({"type": "assistant_response", "id": "test", "text": "Test"})
            with patch.object(capture.sys, "stdout", BadOutput()):
                capture._write_output()
            self.assertTrue(capture._stop)
            self.assertTrue(capture._output_broken)
        finally:
            capture._output = prior_output
            capture._stop = prior_stop
            capture._output_broken = prior_broken

    def test_speech_worker_reports_encoding_failure(self):
        queue = SpeechQueue()
        queue.put("Test", final=True)
        queue.close()
        result = {"utterances": 0, "error": None}
        with patch.object(speaker.subprocess, "run", side_effect=UnicodeError("bad text")):
            speaker._speak_worker(queue, None, False, result)
        self.assertEqual(result["error"], 1)

    def test_regular_file_input_reaches_eof(self):
        with tempfile.TemporaryFile(mode="w+t") as file:
            file.write(json.dumps({"type": "assistant_response", "id": "test", "text": "Test"}) + "\n")
            file.flush()
            file.seek(0)
            result = subprocess.run(["/usr/bin/python3", str(Path(__file__).resolve().parents[1] / "speak.py"),
                                     "--mode", "complete", "--dry-run"], stdin=file,
                                    capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 0)
        self.assertIn("accepted 1 utterances", result.stderr)

    def test_diagnostic_id_map_is_bounded(self):
        prior = dict(capture._id_tokens)
        try:
            capture._id_tokens.clear()
            for index in range(1100):
                capture._id_token("command-{}".format(index))
            self.assertLessEqual(len(capture._id_tokens), 1024)
        finally:
            capture._id_tokens.clear()
            capture._id_tokens.update(prior)


if __name__ == "__main__":
    unittest.main()
