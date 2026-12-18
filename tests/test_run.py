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
            "    assert 'ELEVENLABS_API_KEY' not in os.environ and 'OPENAI_API_KEY' not in os.environ\n"
            "    out.write(json.dumps(['capture', sys.argv[1:]]) + '\\n')\n"
            "print(json.dumps({'type': 'assistant_response', 'id': 'test', 'text': 'Hello'}))\n"
            "sys.exit(int(os.environ.get('INKFALL_TEST_TAP_EXIT', '0')))\n"
        )
        say = self.root / "adapters" / "say"
        say.mkdir(parents=True)
        (say / "speak.py").write_text(
            "import json, os, sys\n"
            "with open(os.environ['INKFALL_TEST_LOG'], 'a') as out:\n"
            "    out.write(json.dumps(['speaker', sys.argv[1:], sys.stdin.read()]) + '\\n')\n"
            "sys.exit(int(os.environ.get('INKFALL_TEST_SPEAK_EXIT', '0')))\n"
        )
        adapter_dir = self.root / "adapters" / "realtime"
        adapter_dir.mkdir(parents=True)
        (adapter_dir / "RealtimeSpeaker.swift").write_text("// launcher fixture\n")
        (self.root / "adapters" / "PCMPlayer.swift").write_text("// PCM fixture")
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
        eleven = self.root / "adapters" / "elevenlabs"
        eleven.mkdir()
        (eleven / "ElevenLabsSpeaker.swift").touch()
        (eleven / "ElevenLabsStream.swift").touch()
        binary = build_dir / "ElevenLabsSpeaker"
        binary.write_text(realtime.read_text().replace("realtime", "elevenlabs"))
        binary.chmod(0o755)

    def run_launcher(self, *args, tap_exit=0, speak_exit=0, body="", extra_env=None):
        environment = os.environ.copy()
        for variable in ("OPENAI_API_KEY", "ELEVENLABS_API_KEY", "ELEVENLABS_VOICE_ID"):
            environment.pop(variable, None)
        environment.update(extra_env or {})
        environment.update({
            "INKFALL_TEST_LOG": str(self.log),
            "INKFALL_TEST_TAP_EXIT": str(tap_exit),
            "INKFALL_TEST_SPEAK_EXIT": str(speak_exit),
        })
        return subprocess.run([str(self.root / "run.sh"), *args],
                              cwd=self.directory.name, env=environment, input=body, timeout=5,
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
        for flags in [
                ["--stdin", "--unsafe-live"], ["--stdin", "--pipe"], ["--stdin", "--pid", "5"],
                ["--unsafe-live", "--tts", "elevenlabs"],
                ["--unsafe-live", "--tts", "elevenlabs", "--voice", "abc"],
                ["--unsafe-live", "--tts", "elevenlabs", "--mode", "stream", "--dry-run"],
                ["--unsafe-live", "--tts", "elevenlabs", "--voice", "../oops", "--dry-run"]]:
            with self.subTest(flags=flags):
                self.assertEqual(self.run_launcher(*flags).returncode, 2)
        self.assertEqual(self.run_launcher("--unsafe-live", "--tts", "elevenlabs",
                                           extra_env={"ELEVENLABS_API_KEY": "fixture"}).returncode, 2)
        self.assertFalse(self.log.exists())
        self.assertEqual(self.run_launcher("--help").returncode, 0)

    def test_propagates_pipeline_failures(self):
        self.assertEqual(self.run_launcher("--unsafe-live", tap_exit=7).returncode, 7)
        self.assertEqual(self.run_launcher("--unsafe-live", speak_exit=9).returncode, 9)

    def test_speaker_failure_stops_idle_capture(self):
        (self.root / "inkfall.py").write_text(
            "import time\n"
            "print('ready', flush=True)\n"
            "time.sleep(8)\n"
        )
        (self.root / "adapters/say/speak.py").write_text(
            "import sys\n"
            "assert sys.stdin.readline().strip() == 'ready'\n"
            "sys.exit(7)\n"
        )
        result = self.run_launcher("--unsafe-live")
        self.assertEqual(result.returncode, 7, result.stderr)

    def test_selects_realtime_consumer_without_changing_capture(self):
        result = self.run_launcher("--unsafe-live", "--tts", "realtime", "--voice",
                                   "marin", "--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = [json.loads(line) for line in self.log.read_text().splitlines()]
        self.assertEqual(calls[0], ["capture", ["--unsafe-live"]])
        self.assertEqual(calls[1][:2], ["realtime", ["--voice", "marin", "--dry-run"]])
        self.assertIn('"text": "Hello"', calls[1][2])

    def test_elevenlabs_receives_piped_input_without_starting_a_capture(self):
        body = json.dumps({"type": "assistant_response", "id": "x", "text": "Hello!"})
        result = self.run_launcher("--stdin", "--tts", "elevenlabs", "--dry-run", body=body,
                                   extra_env={"ELEVENLABS_VOICE_ID": "test-voice"})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(self.log.read_text()),
                         ["elevenlabs", ["--voice", "test-voice", "--dry-run"], body])

    def test_elevenlabs_takes_a_voice_id_and_does_not_pass_a_key_by_argument(self):
        result = self.run_launcher("--unsafe-live", "--tts", "elevenlabs", "--voice", "demo123",
                                   extra_env={"ELEVENLABS_API_KEY": "fixture", "ELEVENLABS_VOICE_ID": "env"})
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = [json.loads(line) for line in self.log.read_text().splitlines()]
        self.assertEqual(calls[0], ["capture", ["--unsafe-live"]])
        self.assertEqual(calls[1][:2], ["elevenlabs", ["--voice", "demo123"]])
        self.assertEqual(json.loads(calls[1][2])["text"], "Hello")

    def test_stdin_defaults_to_local_speech(self):
        result = self.run_launcher("--stdin", "--dry-run", body="sample")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(self.log.read_text()),
                         ["speaker", ["--mode", "complete", "--dry-run"], "sample"])

    def test_pipes_raw_jsonl_without_starting_a_speaker(self):
        result = self.run_launcher("--unsafe-live", "--pipe", "--pid", "42")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout),
                         {"type": "assistant_response", "id": "test", "text": "Hello"})
        calls = [json.loads(line) for line in self.log.read_text().splitlines()]
        self.assertEqual(calls, [["capture", ["--unsafe-live", "--pid", "42"]]])


if __name__ == "__main__":
    unittest.main()
