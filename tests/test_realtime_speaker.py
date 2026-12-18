#!/usr/bin/python3
"""Offline checks for the optional Realtime JSONL consumer."""

import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SOURCE = Path(__file__).resolve().parents[1] / "adapters/realtime/RealtimeSpeaker.swift"


class RealtimeSpeakerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.directory = tempfile.TemporaryDirectory(prefix="inkfall-realtime-")
        cls.binary = Path(cls.directory.name) / "RealtimeSpeaker"
        subprocess.run(
            ["xcrun", "swiftc", "-parse-as-library", "-O", str(SOURCE.parent.parent / "PCMPlayer.swift"),
             str(SOURCE), "-o", str(cls.binary)],
            check=True,
            capture_output=True,
            text=True,
        )

    @classmethod
    def tearDownClass(cls):
        cls.directory.cleanup()

    def invoke(self, *arguments, lines=()):
        environment = os.environ.copy()
        environment.pop("OPENAI_API_KEY", None)
        body = "\n".join(json.dumps(line) if isinstance(line, dict) else line for line in lines)
        return subprocess.run(
            [str(self.binary), *arguments],
            input=body,
            text=True,
            capture_output=True,
            env=environment,
            timeout=5,
        )

    def test_dry_run_accepts_completed_replies_once_without_api_key(self):
        result = self.invoke(
            "--dry-run",
            lines=[
                {"type": "assistant_delta", "id": "s1-c1", "text": "Hello"},
                {"type": "assistant_response", "id": "s1-c1", "text": "Hello, world."},
                {"type": "assistant_response", "id": "s1-c1", "text": "Hello, world."},
                "not JSON",
                {"type": "assistant_response", "id": "s1-c2", "text": "Résumé complete."},
            ],
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "")
        self.assertIn("Prepared 2 completed Realtime voice requests", result.stderr)

    def test_live_mode_rejects_missing_key_before_network(self):
        result = self.invoke(lines=[{"type": "assistant_response", "id": "a", "text": "Hi"}])
        self.assertEqual(result.returncode, 1)
        self.assertIn("API key is required", result.stderr)
        self.assertEqual(result.stdout, "")

    def test_rejects_invalid_options(self):
        result = self.invoke("--voice")
        self.assertEqual(result.returncode, 1)
        self.assertIn("--voice requires", result.stderr)


if __name__ == "__main__":
    unittest.main()
