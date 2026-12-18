#!/usr/bin/python3
"""Exercise LLDB attach, event extraction, resume, and detach on a mock peer."""

import json
import os
import selectors
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def read_until(stream, predicate, timeout=8):
    selector = selectors.DefaultSelector()
    selector.register(stream, selectors.EVENT_READ)
    deadline = time.monotonic() + timeout
    lines = []
    pending = b""
    while time.monotonic() < deadline:
        if not selector.select(deadline - time.monotonic()):
            break
        chunk = os.read(stream.fileno(), 4096)
        if not chunk:
            break
        pending += chunk
        while b"\n" in pending:
            raw, pending = pending.split(b"\n", 1)
            line = raw.decode().strip()
            lines.append(line)
            if predicate(line):
                return lines
    raise AssertionError("timed out; observed {} lines".format(len(lines)))


def main():
    with tempfile.TemporaryDirectory(prefix="skydivemon-test-") as directory:
        binary = Path(directory) / "mock_peer"
        subprocess.run(["clang", "-O0", "-g", str(ROOT / "tests/mock_peer.c"), "-o", str(binary)], check=True)
        fixture = subprocess.Popen([str(binary)], stdout=subprocess.PIPE, text=True, bufsize=1)
        monitor = None
        try:
            assert fixture.stdout.readline().strip() == "READY"
            script = (
                "import signal, sys; from pathlib import Path; import skydivemon as m; "
                "signal.signal(signal.SIGTERM, m._signal_stop); m._diagnose=True; "
                "m._run(int(sys.argv[1]), Path(sys.argv[2]), test_symbol='mock_receive')"
            )
            monitor = subprocess.Popen(["/usr/bin/python3", "-c", script, str(fixture.pid), str(binary)],
                                       cwd=str(ROOT), stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                       text=True, bufsize=1)
            read_until(monitor.stderr, lambda line: "listening to Skydive PID" in line)
            os.kill(fixture.pid, signal.SIGUSR1)
            result = read_until(monitor.stdout, lambda line: "assistant_response" in line)
            events = [json.loads(line) for line in result]
            assert events == [
                {"type": "assistant_delta", "id": "s0-c1", "text": "Mock "},
                {"type": "assistant_delta", "id": "s0-c1", "text": "response."},
                {"type": "assistant_response", "id": "s0-c1", "text": "Mock response."},
            ], events
            read_until(fixture.stdout, lambda line: "DONE" in line)
            monitor.send_signal(signal.SIGTERM)
            monitor.wait(timeout=8)
            assert monitor.returncode == 0, "monitor exited {}".format(monitor.returncode)
            # The mock must still run after the debugger has detached.
            os.kill(fixture.pid, signal.SIGUSR1)
            read_until(fixture.stdout, lambda line: "DONE" in line)
            print("mock attach, event extraction, resume, and detach passed")
        except Exception:
            if monitor is not None and monitor.poll() is not None:
                print("monitor exited {}: {}".format(monitor.returncode, monitor.stderr.read()),
                      file=sys.stderr)
            print("fixture status: {}".format(fixture.poll()), file=sys.stderr)
            raise
        finally:
            if monitor is not None and monitor.poll() is None:
                monitor.kill()
                monitor.wait(timeout=5)
            if fixture.poll() is None:
                os.kill(fixture.pid, signal.SIGUSR2)
                fixture.wait(timeout=5)


if __name__ == "__main__":
    main()
