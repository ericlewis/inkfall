#!/usr/bin/python3
"""Exercise the launcher without attaching to Skydive or playing audio."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


LAUNCHER = Path(__file__).resolve().parents[1] / "run.sh"


class LauncherTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="inkfall-launcher-")
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name) / "repo with spaces"
        self.root.mkdir()
        shutil.copy2(LAUNCHER, self.root / "run.sh")
        self.log = Path(self.directory.name) / "calls.jsonl"
        (self.root / "inkfall.py").write_text(
            "import json, os, sys\n"
            "with open(os.environ['INKFALL_TEST_LOG'], 'a') as out:\n"
            "    out.write(json.dumps(['capture', sys.argv[1:]]) + '\\n')\n"
            "print(json.dumps({'type': 'assistant_response', 'id': 'test', 'text': 'Hello'}))\n"
            "sys.exit(int(os.environ.get('INKFALL_TEST_TAP_EXIT', '0')))\n"
        )
        (self.root / "speak.py").write_text(
            "import json, os, sys\n"
            "with open(os.environ['INKFALL_TEST_LOG'], 'a') as out:\n"
            "    out.write(json.dumps(['speaker', sys.argv[1:], sys.stdin.read()]) + '\\n')\n"
            "sys.exit(int(os.environ.get('INKFALL_TEST_SPEAK_EXIT', '0')))\n"
        )
        adapter_dir = self.root / "adapters" / "realtime"
        adapter_dir.mkdir(parents=True)
        (adapter_dir / "RealtimeSpeaker.swift").write_text("// launcher fixture\n")
        build_dir = self.root / ".build"
        build_dir.mkdir()
        realtime = build_dir / "RealtimeSpeaker"
        realtime.write_text(
            "#!/usr/bin/python3\n"
            "import json, os, sys\n"
            "with open(os.environ['INKFALL_TEST_LOG'], 'a') as out:\n"
            "    out.write(json.dumps(['realtime', sys.argv[1:], sys.stdin.read()]) + '\\n')\n"
        )
        realtime.chmod(0o755)

    def run_launcher(self, *args, tap_exit=0, speak_exit=0):
        environment = os.environ.copy()
        environment.pop("OPENAI_API_KEY", None)
        environment.update({
            "INKFALL_TEST_LOG": str(self.log),
            "INKFALL_TEST_TAP_EXIT": str(tap_exit),
            "INKFALL_TEST_SPEAK_EXIT": str(speak_exit),
        })
        return subprocess.run([str(self.root / "run.sh"), *args],
                              cwd=self.directory.name, env=environment,
                              text=True, capture_output=True)

    def test_passes_options_and_uses_repo_relative_scripts(self):
        result = self.run_launcher("--unsafe-live", "--mode", "stream", "--voice",
                                   "Test Voice", "--pid", "42", "--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = [json.loads(line) for line in self.log.read_text().splitlines()]
        self.assertEqual(calls[0], ["capture", ["--unsafe-live", "--pid", "42"]])
        self.assertEqual(calls[1][:2], ["speaker", ["--mode", "stream", "--voice",
                                                   "Test Voice", "--dry-run"]])
        self.assertIn('"text": "Hello"', calls[1][2])

    def test_rejects_missing_live_flag_before_starting_children(self):
        self.assertEqual(self.run_launcher().returncode, 2)
        self.assertEqual(self.run_launcher("--unsafe-live", "--mode", "other").returncode, 2)
        self.assertEqual(self.run_launcher("--unsafe-live", "--tts", "other").returncode, 2)
        self.assertEqual(self.run_launcher("--unsafe-live", "--tts", "realtime",
                                           "--mode", "stream").returncode, 2)
        self.assertEqual(self.run_launcher("--unsafe-live", "--tts", "none",
                                           "--mode", "stream").returncode, 2)
        self.assertEqual(self.run_launcher("--unsafe-live", "--pipe",
                                           "--tts", "say").returncode, 2)
        self.assertEqual(self.run_launcher("--unsafe-live", "--tts", "realtime").returncode, 2)
        self.assertEqual(self.run_launcher("--unsafe-live", "--pid", "0").returncode, 2)
        self.assertFalse(self.log.exists())
        self.assertEqual(self.run_launcher("--help").returncode, 0)

    def test_propagates_pipeline_failures(self):
        self.assertEqual(self.run_launcher("--unsafe-live", tap_exit=7).returncode, 7)
        self.assertEqual(self.run_launcher("--unsafe-live", speak_exit=9).returncode, 9)

    def test_selects_realtime_consumer_without_changing_capture(self):
        result = self.run_launcher("--unsafe-live", "--tts", "realtime", "--voice",
                                   "marin", "--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = [json.loads(line) for line in self.log.read_text().splitlines()]
        self.assertEqual(calls[0], ["capture", ["--unsafe-live"]])
        self.assertEqual(calls[1][:2], ["realtime", ["--voice", "marin", "--dry-run"]])
        self.assertIn('"text": "Hello"', calls[1][2])

    def test_pipes_raw_jsonl_without_starting_a_speaker(self):
        result = self.run_launcher("--unsafe-live", "--pipe", "--pid", "42")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout),
                         {"type": "assistant_response", "id": "test", "text": "Hello"})
        calls = [json.loads(line) for line in self.log.read_text().splitlines()]
        self.assertEqual(calls, [["capture", ["--unsafe-live", "--pid", "42"]]])



if __name__ == "__main__":
    unittest.main()
