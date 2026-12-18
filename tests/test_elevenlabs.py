#!/usr/bin/python3
"""Exercise the ElevenLabs adapter without network access or audio output."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class ElevenLabsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory(prefix="inkfall-eleven-")
        cls.addClassCleanup(cls.temp.cleanup)
        cls.root = Path(cls.temp.name) / "checkout with spaces"
        cls.root.mkdir()
        shutil.copy2(ROOT / "run.sh", cls.root)
        shutil.copytree(ROOT / "cmd", cls.root / "cmd")
        shutil.copytree(ROOT / "adapters", cls.root / "adapters")
        cls.mock = cls.root / "test-stream"
        cls.environment = os.environ.copy()
        for name in ("ELEVENLABS_API_KEY", "ELEVENLABS_VOICE_ID"):
            cls.environment.pop(name, None)
        subprocess.run([
            "xcrun", "swiftc", "-parse-as-library", "-warnings-as-errors",
            str(cls.root / "adapters/elevenlabs/ElevenLabsStream.swift"),
            str(ROOT / "tests/mock_elevenlabs.swift"), "-o", str(cls.mock)
        ], env=cls.environment, check=True)

    def assert_mock_passes(self, *args):
        result = subprocess.run([str(self.mock), *args], env=self.environment,
                                capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "passed")

    def test_new_requests_interrupt_active_and_queued_speech_unless_disabled(self):
        for scenario in ("default", "no-barge-in"):
            for source in ("typed", "spoken_summary"):
                with self.subTest(scenario=scenario, source=source):
                    self.assert_mock_passes(scenario, source)

    def test_stream_rejects_bad_responses(self):
        for scenario in ("short", "denied", "wrong-format"):
            with self.subTest(scenario=scenario):
                self.assert_mock_passes(scenario)

    def test_standalone_build_and_dry_run(self):
        environment = self.environment
        line = {"type": "assistant_response", "id": "x", "text": "Hello\nthere!"}
        events = [dict(line, type="assistant_delta"), line, line,
                  dict(line, id="y", text=" "), dict(line, id="z", text="Café")]
        data = "not json\n" + "\n".join(map(json.dumps, events))
        result = subprocess.run([str(self.root / "run.sh"), "--stdin", "--tts",
                                 "elevenlabs", "--voice", "demo", "--dry-run"],
                                input=data, env=environment, cwd=self.temp.name,
                                capture_output=True, text=True, timeout=90)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "")
        self.assertIn("Prepared 2 requests", result.stderr)
        self.assertNotIn("Hello", result.stderr)

        # The compiled program is a JSONL consumer in its own right.
        binary = self.root / ".build/ElevenLabsSpeaker"
        help_text = subprocess.check_output([str(binary), "--help"], env=environment, text=True, timeout=5)
        self.assertIn("--no-barge-in", help_text)
        result = subprocess.run([str(binary), "--no-barge-in", "--dry-run"], input=data,
                                env=environment, capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Prepared 2 requests", result.stderr)
        for args in ([], ["--voice", "demo"], ["--dry-run", "--voice", "../bad"]):
            with self.subTest(args=args):
                result = subprocess.run([str(binary), *args], input=data, env=environment,
                                        capture_output=True, text=True, timeout=5)
                self.assertEqual(result.returncode, 2)
                self.assertNotIn("Hello", result.stderr)


if __name__ == "__main__":
    unittest.main()
