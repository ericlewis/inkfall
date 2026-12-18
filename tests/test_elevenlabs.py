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
        shutil.copytree(ROOT / "adapters", cls.root / "adapters")
        cls.mock = cls.root / "test-stream"
        subprocess.run([
            "xcrun", "swiftc", "-parse-as-library", "-warnings-as-errors",
            str(cls.root / "adapters/elevenlabs/ElevenLabsStream.swift"),
            str(ROOT / "tests/mock_elevenlabs.swift"), "-o", str(cls.mock)
        ], check=True)

    def test_stream_plays_while_receiving_and_cancels_superseded_speech(self):
        for scenario in ("first", "short", "denied", "wrong-format"):
            with self.subTest(scenario=scenario):
                result = subprocess.run([str(self.mock), scenario], capture_output=True,
                                        text=True, timeout=5)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.strip(), "passed")

    def test_standalone_build_and_dry_run(self):
        environment = os.environ.copy()
        for name in ("ELEVENLABS_API_KEY", "ELEVENLABS_VOICE_ID", "OPENAI_API_KEY"):
            environment.pop(name, None)
        line = {"type": "assistant_response", "id": "x", "text": "Hello\nthere!"}
        events = [dict(line, type="assistant_delta"), line, line,
                  dict(line, id="y", text=" "), dict(line, id="z", text="Café")]
        data = "not json\n" + "\n".join(map(json.dumps, events))
        result = subprocess.run([str(self.root / "run.sh"), "--stdin", "--tts",
                                 "elevenlabs", "--voice", "demo", "--dry-run"],
                                input=data, env=environment, capture_output=True, text=True, timeout=45)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "")
        self.assertIn("Prepared 2 requests", result.stderr)
        self.assertNotIn("Hello", result.stderr)

        # The compiled program is a JSONL consumer in its own right.
        binary = self.root / ".build/ElevenLabsSpeaker"
        for args in ([], ["--voice", "demo"], ["--dry-run", "--voice", "../bad"]):
            with self.subTest(args=args):
                result = subprocess.run([str(binary), *args], input=data, env=environment,
                                        capture_output=True, text=True, timeout=5)
                self.assertEqual(result.returncode, 2)
                self.assertNotIn("Hello", result.stderr)


if __name__ == "__main__":
    unittest.main()
