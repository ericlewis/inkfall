#!/usr/bin/python3
"""Exercise the launcher without attaching to Skydive or playing audio."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class LauncherTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        subprocess.run([ROOT / "run.sh", "--help"], stdout=subprocess.DEVNULL, check=True, timeout=90)

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="inkfall-launcher-")
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name) / "repo with spaces"
        self.root.mkdir()
        self.log = Path(self.directory.name) / "calls.jsonl"
        (self.root / "inkfall.py").write_text(
            "import json, os, sys\n"
            "with open(os.environ['INKFALL_TEST_LOG'], 'a') as out:\n"
            "    assert 'ELEVENLABS_API_KEY' not in os.environ\n"
            "    out.write(json.dumps(['capture', sys.argv[1:]]) + '\\n')\n"
            "print(json.dumps({'type': 'assistant_response', 'id': 'test', 'text': 'Hello'}))\n"
            "sys.exit(int(os.environ.get('INKFALL_TEST_TAP_EXIT', '0')))\n"
        )
        say = self.root / "adapters" / "say"
        say.mkdir(parents=True)
        (say / "speak.py").write_text(
            "import json, os, sys\n"
            "with open(os.environ['INKFALL_TEST_LOG'], 'a') as out:\n"
            "    assert 'ELEVENLABS_API_KEY' not in os.environ\n"
            "    out.write(json.dumps(['speaker', sys.argv[1:], sys.stdin.read()]) + '\\n')\n"
            "sys.exit(int(os.environ.get('INKFALL_TEST_SPEAK_EXIT', '0')))\n"
        )
        eleven = self.root / "adapters" / "elevenlabs"
        eleven.mkdir()
        for name in ("PCMPlayer.swift", "ElevenLabsSpeaker.swift", "ElevenLabsStream.swift"):
            (eleven / name).touch()
        build_dir = self.root / ".build"
        build_dir.mkdir()
        shutil.copy2(ROOT / ".build/inkfall", build_dir / "inkfall")
        binary = build_dir / "ElevenLabsSpeaker"
        binary.write_text(
            "#!/usr/bin/python3\n"
            "import json, os, sys\n"
            "key = os.environ.get('ELEVENLABS_API_KEY')\n"
            "assert key == (None if '--dry-run' in sys.argv else 'fixture')\n"
            "with open(os.environ['INKFALL_TEST_LOG'], 'a') as out:\n"
            "    out.write(json.dumps(['elevenlabs', sys.argv[1:], sys.stdin.read()]) + '\\n')\n"
        )
        binary.chmod(0o755)

    def run_launcher(self, *args, tap_exit=0, speak_exit=0, body="", extra_env=None):
        environment = os.environ.copy()
        for variable in ("ELEVENLABS_API_KEY", "ELEVENLABS_VOICE_ID"):
            environment.pop(variable, None)
        environment.update(extra_env or {})
        environment.update({
            "INKFALL_TEST_LOG": str(self.log),
            "INKFALL_TEST_TAP_EXIT": str(tap_exit),
            "INKFALL_TEST_SPEAK_EXIT": str(speak_exit),
        })
        return subprocess.run([str(self.root / ".build/inkfall"), *args],
                              cwd=self.directory.name, env=environment, input=body, timeout=5,
                              text=True, capture_output=True)

    def test_passes_options_and_uses_repo_relative_scripts(self):
        result = self.run_launcher("--unsafe-live", "--mode", "stream", "--voice",
                                   "Test Voice", "--pid", "42", "--dry-run",
                                   extra_env={"ELEVENLABS_API_KEY": "fixture"})
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = [json.loads(line) for line in self.log.read_text().splitlines()]
        self.assertEqual(calls[0], ["capture", ["--unsafe-live", "--pid", "42"]])
        self.assertEqual(calls[1][:2], ["speaker", ["--mode", "stream", "--voice",
                                                   "Test Voice", "--dry-run"]])
        self.assertIn('"text": "Hello"', calls[1][2])

    def test_no_barge_in_applies_only_to_the_speaker(self):
        for voice, speaker in (("say", "speaker"), ("elevenlabs", "elevenlabs")):
            with self.subTest(voice=voice):
                result = self.run_launcher("--unsafe-live", "--tts", voice, "--no-barge-in", "--dry-run",
                                           extra_env={"ELEVENLABS_API_KEY": "fixture"})
                self.assertEqual(result.returncode, 0, result.stderr)
                calls = [json.loads(line) for line in self.log.read_text().splitlines()]
                self.assertEqual(calls[0], ["capture", ["--unsafe-live"]])
                mode = ["--mode", "complete"] if voice == "say" else []
                self.assertEqual(calls[1][:2], [speaker, [*mode, "--no-barge-in", "--dry-run"]])
                self.log.unlink()

    def test_barge_in_can_be_disabled_on_the_receiving_side_of_a_pipe(self):
        capture = self.run_launcher("--unsafe-live", "--pipe")
        self.assertEqual(capture.returncode, 0, capture.stderr)
        speaker = self.run_launcher("--stdin", "--no-barge-in", body=capture.stdout)
        self.assertEqual(speaker.returncode, 0, speaker.stderr)
        self.assertEqual([json.loads(line) for line in self.log.read_text().splitlines()], [
            ["capture", ["--unsafe-live"]],
            ["speaker", ["--mode", "complete", "--no-barge-in"], capture.stdout],
        ])

    def test_invalid_options_fail_before_starting_helpers(self):
        for flags in [
                [], ["--stdin", "--stdin"], ["--unsafe-live=false"], ["--stdin", "extra"],
                ["--stdin", "--mode"], ["--stdin", "--voice", "--dry-run"],
                ["--unsafe-live", "--mode", "other"], ["--unsafe-live", "--tts", "other"],
                ["--unsafe-live", "--tts", "none", "--mode", "stream"],
                ["--unsafe-live", "--pipe", "--tts", "say"], ["--stdin", "--tts", "say", "--tts", "say"],
                ["--stdin", "--unsafe-live"], ["--stdin", "--pipe"], ["--stdin", "--pid", "5"],
                ["--stdin", "--barge-in"], ["--unsafe-live", "--pipe", "--no-barge-in"],
                ["--unsafe-live", "--pipe", "--dry-run"], ["--unsafe-live", "--tts", "none", "--voice", "Alex"],
                ["--service"], ["--stdin", "--service"],
                ["--unsafe-live", "--tts", "elevenlabs"],
                ["--unsafe-live", "--tts", "elevenlabs", "--voice", "abc"],
                ["--unsafe-live", "--tts", "elevenlabs", "--mode", "stream", "--dry-run"]]:
            with self.subTest(flags=flags):
                self.assertEqual(self.run_launcher(*flags).returncode, 2)
        for pid in ("0", "+1", "01", "-42", "2147483648"):
            with self.subTest(pid=pid):
                self.assertEqual(self.run_launcher("--unsafe-live", "--pid", pid).returncode, 2)
        for flags in (["--service"], ["--pipe"], ["--no-barge-in"], ["--dry-run"],
                      ["--mode", "complete"], ["--tts", "say"], ["--voice", "Alex"]):
            with self.subTest(service=flags):
                self.assertEqual(self.run_launcher("--unsafe-live", "--service", *flags).returncode, 2)
        self.assertEqual(self.run_launcher("--unsafe-live", "--tts", "elevenlabs",
                                           extra_env={"ELEVENLABS_API_KEY": "fixture"}).returncode, 2)
        self.assertFalse(self.log.exists())

    def test_help_does_not_launch_helpers(self):
        for flag in ("--help", "-h"):
            result = self.run_launcher(flag)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("--no-barge-in", result.stdout)
        self.assertFalse(self.log.exists())

    def test_elevenlabs_voice_id_matches_adapter_limits(self):
        args = ["--stdin", "--tts", "elevenlabs", "--dry-run", "--voice"]
        for voice in ("", "a b", "../oops", "demo\n", "café", "x" * 129):
            with self.subTest(voice=voice):
                self.assertEqual(self.run_launcher(*args, voice).returncode, 2)
        self.assertFalse(self.log.exists())
        for voice in ("Demo_123-abc", "x" * 128):
            self.assertEqual(self.run_launcher(*args, voice).returncode, 0)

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
        for flags in (["--pipe"], ["--tts", "none"]):
            with self.subTest(flags=flags):
                result = self.run_launcher("--unsafe-live", *flags, "--pid", "42")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(json.loads(result.stdout),
                                 {"type": "assistant_response", "id": "test", "text": "Hello"})
                self.assertEqual(json.loads(self.log.read_text()), ["capture", ["--unsafe-live", "--pid", "42"]])
                self.log.unlink()


if __name__ == "__main__":
    unittest.main()
