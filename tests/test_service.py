#!/usr/bin/python3
"""Drive the private menu protocol with silent, local capture and speaker stubs."""

import json
import os
from pathlib import Path
import select
import shutil
import signal
import subprocess
import tempfile
import time
import unittest


ROOT = Path(__file__).resolve().parents[1]

CAPTURE = """
import os, sys
from pathlib import Path
assert sys.argv[1:] == ["--unsafe-live", "--pid", "42"]
assert "ELEVENLABS_API_KEY" not in os.environ
root = Path(__file__).parent
with (root / "captures").open("a") as log:
    print(os.getpid(), file=log)
with (root / "events").open() as events:
    print("listening to Skydive PID 42", file=sys.stderr, flush=True)
    for line in events:
        print(line, end="", flush=True)
"""

SPEAKER = """
import json, os, sys
from pathlib import Path
assert "ELEVENLABS_API_KEY" not in os.environ
root = Path(__file__).parents[2]
with (root / "spoken").open("w") as log:
    for line in sys.stdin:
        print(json.dumps([os.getpid(), sys.argv[1:], json.loads(line)]), file=log, flush=True)
"""

REQUEST = {"type": "request_started", "id": "q1", "source": "typed"}


def payload(event):
    return (json.dumps(event) + "\n").encode()


def reply(number):
    return {"type": "assistant_response", "id": f"line-{number}", "text": f"private-{number}"}


class ServiceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.environment = os.environ.copy()
        cls.environment.pop("ELEVENLABS_API_KEY", None)
        subprocess.run([ROOT / "run.sh", "--help"], stdout=subprocess.DEVNULL, check=True,
                       env=cls.environment, timeout=90)

    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="inkfall-service-")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        (self.root / "inkfall.py").write_text(CAPTURE)
        say = self.root / "adapters/say"
        say.mkdir(parents=True)
        (say / "speak.py").write_text(SPEAKER)
        for name in ("events", "spoken"):
            os.mkfifo(self.root / name)
        self.events = os.open(self.root / "events", os.O_RDWR)
        self.addCleanup(os.close, self.events)
        self.spoken = os.fdopen(os.open(self.root / "spoken", os.O_RDWR), "rb", buffering=0)
        self.addCleanup(self.spoken.close)

        binary = self.root / ".build/inkfall"
        binary.parent.mkdir()
        shutil.copy2(ROOT / ".build/inkfall", binary)
        self.service = subprocess.Popen(
            [binary, "--unsafe-live", "--service", "--pid", "42"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            bufsize=0, env=self.environment)
        self.addCleanup(self.shutdown)

    def shutdown(self):
        self.service.stdin.close()
        if self.service.poll() is None:
            try:
                self.service.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self.service.kill()
                self.service.wait()
                raise
        self.service.stdout.close()
        self.service.stderr.close()

    def receive(self, stream, deadline):
        ready, _, _ = select.select([stream], [], [], max(0, deadline - time.monotonic()))
        self.assertTrue(ready, "service fixture timed out")
        line = stream.readline()
        self.assertTrue(line, "service closed unexpectedly")
        if stream == self.service.stdout:
            self.assertNotIn(b"private-", line)
        return json.loads(line)

    def control(self, command, state):
        self.service.stdin.write(payload(command))
        deadline = time.monotonic() + 5
        while True:
            status = self.receive(self.service.stdout, deadline)
            self.assertNotEqual(status.get("state"), "error", status)
            if status.get("state") == state:
                return

    def configure(self, voice="", barge_in=True):
        self.control({"type": "configure", "tts": "say", "voice": voice, "barge_in": barge_in},
                     "listening")

    def send(self, *events):
        os.write(self.events, b"".join(map(payload, events)))

    def spoken_event(self, expected):
        pid, args, event = self.receive(self.spoken, time.monotonic() + 5)
        self.assertEqual(event, expected)
        return pid, args

    def test_invalid_initial_settings_do_not_start_capture_or_echo_secrets(self):
        bad = {"type": "configure", "tts": "say", "voice": "", "barge_in": True,
               "api_key": "private-key"}
        out, err = self.service.communicate(payload(bad), timeout=5)
        self.assertNotEqual(self.service.returncode, 0)
        self.assertEqual(json.loads(out), {"state": "error"})
        self.assertNotIn(b"private-key", err)
        self.assertFalse((self.root / "captures").exists())

    def test_lost_status_reader_releases_children_with_control_pipe_open(self):
        self.configure()
        self.send(reply(1))
        speaker, _ = self.spoken_event(reply(1))
        capture = int((self.root / "captures").read_text())

        # Trigger a status write without closing stdin or replacing the speaker.
        self.service.stdout.close()
        self.service.stdin.write(payload({"type": "configure", "tts": "say",
                                          "voice": "", "barge_in": False}))
        self.assertEqual(self.service.wait(timeout=5), 0)
        self.assertFalse(self.service.stdin.closed)
        for pid in (capture, speaker):
            with self.assertRaises(ProcessLookupError):
                os.kill(pid, 0)

    def test_interrupt_releases_capture_and_speech(self):
        self.configure()
        self.send(reply(1))
        speaker, _ = self.spoken_event(reply(1))
        capture = int((self.root / "captures").read_text())
        self.service.send_signal(signal.SIGINT)
        self.assertEqual(self.service.wait(timeout=5), 0)
        for pid in (capture, speaker):
            with self.assertRaises(ProcessLookupError):
                os.kill(pid, 0)

    def test_switching_to_cloud_only_gives_that_player_the_key(self):
        sources = self.root / "adapters/elevenlabs"
        sources.mkdir()
        for name in ("PCMPlayer", "ElevenLabsStream", "ElevenLabsSpeaker"):
            (sources / f"{name}.swift").touch()
        cloud = self.root / ".build/ElevenLabsSpeaker"
        cloud.write_text("""#!/usr/bin/python3
import json, os, sys
from pathlib import Path
assert os.environ["ELEVENLABS_API_KEY"] == "private-key"
assert sys.argv[1:] == ["--voice", "voice-id"]
with (Path(__file__).parents[1] / "spoken").open("w") as log:
    for line in sys.stdin:
        print(json.dumps([os.getpid(), sys.argv[1:], json.loads(line)]), file=log, flush=True)
""")
        cloud.chmod(0o700)
        self.control({"type": "configure", "tts": "elevenlabs", "voice": "voice-id",
                      "barge_in": True, "api_key": "private-key"}, "listening")
        self.send(reply(1))
        remote, _ = self.spoken_event(reply(1))
        self.configure()
        self.send(reply(2))
        local, _ = self.spoken_event(reply(2))
        self.assertNotEqual(remote, local)
        self.service.stdin.close()
        self.assertEqual(self.service.wait(timeout=5), 0)
        self.assertNotIn(b"private-key", self.service.stdout.read() + self.service.stderr.read())
        self.assertEqual(len((self.root / "captures").read_text().splitlines()), 1)

    def test_reconfigure_mute_and_disconnect(self):
        self.configure()
        self.send(REQUEST, reply(1))
        first, _ = self.spoken_event(REQUEST)
        self.assertEqual(self.spoken_event(reply(1))[0], first)

        # Disabling interruptions filters only the control event.
        self.configure(barge_in=False)
        self.send(dict(REQUEST, id="q2"), reply(2))
        self.assertEqual(self.spoken_event(reply(2))[0], first)

        self.configure(voice="Test Voice")
        self.send(reply(3))
        second, args = self.spoken_event(reply(3))
        self.assertNotEqual(first, second)
        self.assertIn("Test Voice", args)

        self.control({"type": "stop_speaking"}, "muted")
        replacement = dict(REQUEST, id="q3", source="spoken_summary")
        self.send(reply(4), replacement, reply(5))
        third, _ = self.spoken_event(replacement)
        self.assertNotEqual(second, third)
        self.assertEqual(self.spoken_event(reply(5))[0], third)

        self.service.stdin.close()
        self.assertEqual(self.service.wait(timeout=5), 0)
        self.assertNotIn(b"private-", self.service.stdout.read())
        self.assertNotIn(b"private-", self.service.stderr.read())
        captures = (self.root / "captures").read_text().splitlines()
        self.assertEqual(len(captures), 1)
        for pid in (int(captures[0]), first, second, third):
            with self.assertRaises(ProcessLookupError):
                os.kill(pid, 0)


if __name__ == "__main__":
    unittest.main()
