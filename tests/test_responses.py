#!/usr/bin/python3
"""Protocol and TTS chunking checks using synthetic command events."""

import queue as queue_module
import json
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from inkfall import ResponseAssembler
from adapters.say.speak import SpeechInput, SpeechQueue
import inkfall as capture
from adapters.say import speak as speaker


def update(command_id, op, **fields):
    return {"type": "computer.commands", "updates": [
        {"command_id": command_id, "op": op, **fields}
    ]}


def memory_tasks(*tasks):
    return {"type": "memory.update", "update": {"upsert_tasks": list(tasks)}}


class ResponseAssemblerTests(unittest.TestCase):
    def test_complete_text1_response_and_duplicate_ready(self):
        assembler = ResponseAssembler(run_id="test")
        ready = update("reply-1", "ready", command={
            "type": "computer.ink", "tool": "text1", "text": "Hello again."
        })
        self.assertEqual(assembler.feed(ready), [{
            "type": "assistant_response", "id": "test-s0-c1", "text": "Hello again."
        }])
        self.assertEqual(assembler.feed(ready), [])

    def test_unrelated_and_cancelled_commands_are_silent(self):
        assembler = ResponseAssembler(run_id="test")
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
        assembler = ResponseAssembler(run_id="test")
        assembler.feed(update("reply-2", "begin", command_type="computer.ink",
                              preview={"type": "computer.ink"}))
        self.assertEqual(assembler.feed(update("reply-2", "delta", append="First sentence. ")), [])
        self.assertEqual(assembler.feed(update("reply-2", "delta", append="Last part")), [])
        self.assertEqual(assembler.feed(update("reply-2", "ready", command={
            "type": "computer.ink", "tool": "text1", "text": "First sentence. Last part"
        })), [
            {"type": "assistant_delta", "id": "test-s0-c1", "text": "First sentence. "},
            {"type": "assistant_delta", "id": "test-s0-c1", "text": "Last part"},
            {"type": "assistant_response", "id": "test-s0-c1", "text": "First sentence. Last part"},
        ])

    def test_mismatched_fragments_keep_final_response_only(self):
        assembler = ResponseAssembler(run_id="test")
        assembler.feed(update("reply-3", "delta", append="Old draft"))
        self.assertEqual(assembler.feed(update("reply-3", "ready", command={
            "type": "computer.ink", "tool": "text1", "text": "New answer"
        })), [{"type": "assistant_response", "id": "test-s0-c1", "text": "New answer"}])

    def test_session_restarts_id_namespace(self):
        assembler = ResponseAssembler(run_id="test")
        ready = update("same-id", "ready", command={
            "type": "computer.ink", "tool": "text1", "text": "One"
        })
        self.assertEqual(assembler.feed(ready)[0]["id"], "test-s0-c1")
        assembler.feed({"type": "session.created"})
        self.assertEqual(assembler.feed(ready)[0]["id"], "test-s1-c1")

    def test_process_runs_get_distinct_response_ids(self):
        first = ResponseAssembler()
        second = ResponseAssembler()
        ready = update("same-id", "ready", command={
            "type": "computer.ink", "tool": "text1", "text": "One"
        })
        self.assertNotEqual(first.feed(ready)[0]["id"], second.feed(ready)[0]["id"])

    def test_request_started_once_per_task_id_even_with_identical_text(self):
        assembler = ResponseAssembler(run_id="test")
        first = {"id": "private-task-32", "source": "spoken_summary",
                 "request": "private request text"}
        second = {"id": "private-task-33", "source": "spoken_summary",
                  "request": "private request text"}
        started = assembler.feed(memory_tasks(first, first, second))
        self.assertEqual(started, [
            {"type": "request_started", "id": "test-s0-q1", "source": "spoken_summary"},
            {"type": "request_started", "id": "test-s0-q2", "source": "spoken_summary"},
        ])
        self.assertEqual(assembler.feed(memory_tasks(first, second)), [])
        self.assertEqual(assembler.feed(memory_tasks({
            "id": "private-task-32", "source": "spoken_summary",
            "request": "private revised request",
        })), [])
        self.assertNotIn("private-task", json.dumps(started))
        self.assertNotIn("private request text", json.dumps(started))

    def test_request_started_requires_id_source_and_nonempty_request(self):
        assembler = ResponseAssembler(run_id="test")
        self.assertEqual(assembler.feed(memory_tasks(
            {"id": "later", "request": "private text"},
            {"id": "other", "source": "private source", "request": "private text"},
            {"id": "empty", "source": "typed", "request": "  "},
            {"source": "typed", "request": "private text"},
        )), [])
        self.assertEqual(assembler.feed(memory_tasks(
            {"id": "later", "source": "typed", "request": "private text"},
            {"id": "other", "source": "spoken_summary", "request": "private text"},
        )), [
            {"type": "request_started", "id": "test-s0-q1", "source": "typed"},
            {"type": "request_started", "id": "test-s0-q2", "source": "spoken_summary"},
        ])

    def test_request_started_namespace_resets_on_session_created(self):
        assembler = ResponseAssembler(run_id="test")
        task = {"id": 32, "source": "spoken_summary", "request": "private request"}
        self.assertEqual(assembler.feed(memory_tasks(task))[0]["id"], "test-s0-q1")
        assembler.feed({"type": "session.created"})
        self.assertEqual(assembler.feed(memory_tasks(task))[0]["id"], "test-s1-q1")
        self.assertEqual(assembler.feed(update("reply", "ready", command={
            "type": "computer.ink", "tool": "text1", "text": "Answer"
        })), [{"type": "assistant_response", "id": "test-s1-c1", "text": "Answer"}])

    def test_new_request_suppresses_old_command_ready_but_allows_new_command(self):
        assembler = ResponseAssembler(run_id="test")
        assembler.feed(update("old", "begin", command_type="computer.ink"))
        assembler.feed(update("old", "delta", append="Old draft"))
        task = {"id": "new-task", "source": "spoken_summary", "request": "Shorter please"}
        self.assertEqual(assembler.feed(memory_tasks(task)), [
            {"type": "request_started", "id": "test-s0-q1", "source": "spoken_summary"}
        ])
        self.assertEqual(assembler.feed(update("old", "ready", command={
            "type": "computer.ink", "tool": "text1", "text": "Old draft"
        })), [])
        assembler.feed(update("new", "begin", command_type="computer.ink"))
        self.assertEqual(assembler.feed(update("new", "ready", command={
            "type": "computer.ink", "tool": "text1", "text": "New answer"
        })), [{"type": "assistant_response", "id": "test-s0-c1", "text": "New answer"}])

    def test_repeated_task_upsert_does_not_suppress_active_new_command(self):
        assembler = ResponseAssembler(run_id="test")
        task = {"id": "task", "source": "typed", "request": "Make a list"}
        self.assertEqual(len(assembler.feed(memory_tasks(task))), 1)
        assembler.feed(update("new", "begin", command_type="computer.ink"))
        self.assertEqual(assembler.feed(memory_tasks(task)), [])
        self.assertEqual(assembler.feed(update("new", "ready", command={
            "type": "computer.ink", "tool": "text1", "text": "New answer"
        })), [{"type": "assistant_response", "id": "test-s0-c1", "text": "New answer"}])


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
        process = Mock()
        process.communicate.side_effect = UnicodeError("bad text")
        with patch.object(speaker.subprocess, "Popen", return_value=process):
            speaker._speak_worker(queue, None, False, result)
        self.assertEqual(result["error"], 1)

    def test_speech_worker_reports_timeout(self):
        queue = SpeechQueue()
        queue.put("Test", final=True)
        queue.close()
        result = {"utterances": 0, "error": None}
        process = Mock()
        process.poll.return_value = None
        process.communicate.side_effect = subprocess.TimeoutExpired("say", 600)
        with patch.object(speaker.subprocess, "Popen", return_value=process):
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
        self.assertEqual(result.stderr.strip(), "accepted 1 utterance")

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
