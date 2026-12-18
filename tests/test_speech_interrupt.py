#!/usr/bin/python3
"""Offline interruption checks using a fake, silent say process."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from adapters.say import speak


FAKE_SAY = """\
import json
from pathlib import Path
import signal
import sys
import time

signal.signal(signal.SIGTERM, signal.SIG_IGN)
text = sys.stdin.read()
if text:
    with open(sys.argv[1], 'a', encoding='utf-8') as log:
        log.write(json.dumps(text) + '\\n')
        log.flush()
if text == 'old':
    release = Path(sys.argv[1]).with_suffix('.release')
    deadline = time.monotonic() + 5
    while not release.exists():
        if time.monotonic() >= deadline:
            sys.exit(1)
        time.sleep(0.01)
"""


class SpeechInterruptionTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="inkfall-speech-")
        self.addCleanup(self.directory.cleanup)
        self.script = Path(self.directory.name) / "fake_say.py"
        self.script.write_text(FAKE_SAY)
        self.log = Path(self.directory.name) / "spoken.jsonl"

    def spoken(self):
        if not self.log.exists():
            return []
        return [json.loads(line) for line in self.log.read_text().splitlines()]

    def wait_for(self, predicate):
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline:
            if predicate():
                return
            time.sleep(0.01)
        self.fail("fake speaker did not reach the expected state")

    def start_worker(self, queue):
        result = {"utterances": 0, "error": None}
        worker = threading.Thread(target=speak._speak_worker,
                                  args=(queue, None, False, result), daemon=True)
        worker.start()
        return worker, result

    def fake_popen(self, original):
        def spawn(_command, **kwargs):
            return original([sys.executable, str(self.script), str(self.log)], **kwargs)
        return spawn

    def test_no_barge_in_keeps_active_and_queued_speech(self):
        queue = speak.SpeechQueue()
        consumer = speak.SpeechInput("complete", queue, barge_in=False)
        original = subprocess.Popen
        with patch.object(speak.subprocess, "Popen", side_effect=self.fake_popen(original)):
            worker, result = self.start_worker(queue)
            consumer.feed({"type": "assistant_response", "id": "old-id", "text": "old"})
            self.wait_for(lambda: self.spoken() == ["old"])
            active = queue.active
            consumer.feed({"type": "assistant_response", "id": "queued-id", "text": "queued"})
            consumer.feed({"type": "request_started", "id": "task-2", "source": "spoken_summary"})
            consumer.feed({"type": "assistant_response", "id": "new-id", "text": "new"})
            queue.close()
            status_before_release = active.poll()
            self.log.with_suffix(".release").touch()
            worker.join(timeout=3)
        self.assertFalse(worker.is_alive())
        self.assertIsNone(status_before_release)
        self.assertEqual(self.spoken(), ["old", "queued", "new"])
        self.assertIsNone(result["error"])

    def test_new_request_stops_active_speech_and_clears_queue(self):
        queue = speak.SpeechQueue()
        consumer = speak.SpeechInput("complete", queue)
        original = subprocess.Popen
        with patch.object(speak.subprocess, "Popen", side_effect=self.fake_popen(original)):
            worker, result = self.start_worker(queue)
            consumer.feed({"type": "assistant_response", "id": "old-id", "text": "old"})
            self.wait_for(lambda: self.spoken() == ["old"])
            consumer.feed({"type": "assistant_response", "id": "queued-id", "text": "queued"})
            started = time.monotonic()
            consumer.feed({"type": "request_started", "id": "task-2", "source": "spoken_summary"})
            self.assertLess(time.monotonic() - started, 2)
            consumer.feed({"type": "assistant_response", "id": "new-id", "text": "new"})
            queue.close()
            worker.join(timeout=3)
        self.assertFalse(worker.is_alive())
        self.assertEqual(self.spoken(), ["old", "new"])
        self.assertIsNone(result["error"])

    def test_request_before_process_registration_drops_stale_utterance(self):
        queue = speak.SpeechQueue()
        consumer = speak.SpeechInput("complete", queue)
        original = subprocess.Popen
        spawning = threading.Event()
        release = threading.Event()
        calls = 0

        def delayed_spawn(command, **kwargs):
            nonlocal calls
            calls += 1
            if calls == 1:
                spawning.set()
                if not release.wait(timeout=3):
                    raise RuntimeError("test did not release spawn")
            return self.fake_popen(original)(command, **kwargs)

        with patch.object(speak.subprocess, "Popen", side_effect=delayed_spawn):
            worker, result = self.start_worker(queue)
            consumer.feed({"type": "assistant_response", "id": "old-id", "text": "old"})
            self.assertTrue(spawning.wait(timeout=3))
            consumer.feed({"type": "request_started", "id": "task-2", "source": "typed"})
            consumer.feed({"type": "assistant_response", "id": "new-id", "text": "new"})
            queue.close()
            release.set()
            worker.join(timeout=3)
        self.assertFalse(worker.is_alive())
        self.assertEqual(self.spoken(), ["new"])
        self.assertIsNone(result["error"])

    def test_no_barge_in_keeps_stream_prefix_and_its_late_final(self):
        queue = speak.SpeechQueue()
        consumer = speak.SpeechInput("stream", queue, barge_in=False)
        consumer.feed({"type": "assistant_delta", "id": "old-id", "text": "Old sentence. Rem"})
        consumer.feed({"type": "request_started", "id": "task-2", "source": "typed"})
        consumer.feed({"type": "assistant_response", "id": "old-id",
                       "text": "Old sentence. Remaining words."})
        consumer.feed({"type": "assistant_response", "id": "new-id", "text": "New answer."})
        self.assertEqual(list(queue.items), [
            ("Old sentence.", False), ("Remaining words.", True), ("New answer.", True)
        ])

    def test_request_discards_stream_prefix_and_its_late_final(self):
        queue = speak.SpeechQueue()
        consumer = speak.SpeechInput("stream", queue)
        consumer.feed({"type": "assistant_delta", "id": "old-id", "text": "Old sentence. "})
        self.assertEqual(len(queue.items), 1)
        consumer.feed({"type": "request_started", "id": "task-2", "source": "typed"})
        consumer.feed({"type": "assistant_response", "id": "old-id",
                       "text": "Old sentence. Remaining words."})
        consumer.feed({"type": "assistant_response", "id": "new-id", "text": "New answer."})
        self.assertEqual(list(queue.items), [("New answer.", True)])


if __name__ == "__main__":
    unittest.main()
