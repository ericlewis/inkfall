#!/usr/bin/python3
"""Exercise LLDB attach, event extraction, resume, and detach on a mock peer."""

import json
import os
import re
import selectors
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
MOCK_ARGUMENTS = (
    "int(sys.argv[1]), Path(sys.argv[2]), "
    "test_symbol='mock_receive', test_return_symbol='mock_return'"
)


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


def assert_pause_report(stderr, extra_packets=0):
    report = re.search(r"breakpoint handling to resume count=(\d+) max_ms=([\d.]+) p95_upper_ms=([\d.]+)",
                       stderr)
    assert report is not None, stderr
    # Nine receive events and a valid payload from the wrong caller.
    assert int(report.group(1)) >= 10 + extra_packets, report.group(0)
    return tuple(float(value) for value in report.groups())


def wait_for_file(path, timeout=4):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if path.exists():
            return
        time.sleep(0.01)
    raise AssertionError("sink did not reach {}".format(path.name))


def check_invalid_stream(binary, gate):
    # The first update looks speakable. Reject the entire batch before
    # publishing it, and never release the valid reply queued behind it.
    batch = {"type": "computer.commands", "updates": [
        {"op": "ready", "command_id": "synthetic-private-id",
         "command": {"type": "computer.ink", "tool": "text1",
                     "text": "synthetic-private-reply"}},
        {"op": "ready", "command_id": "synthetic-private-bad",
         "command": {"type": "computer.ink", "tool": "text1", "text": False}},
    ]}
    script = f"""
import sys, time
from pathlib import Path
import inkfall as m

m._diagnose = m._diagnose_schema = m._trace_updates = True
m._marker = 'synthetic-private'
gate = Path(sys.argv[3])
original = m._process_event_bytes
def delayed(payload):
    while not gate.exists():
        time.sleep(0.01)
    original(payload)
m._process_event_bytes = delayed
try:
    m._run({MOCK_ARGUMENTS})
except RuntimeError as error:
    print(error, file=sys.stderr)
    sys.exit(3)
"""
    fixture = subprocess.Popen([binary, json.dumps(batch)], stdout=subprocess.PIPE)
    monitor = None
    try:
        read_until(fixture.stdout, lambda line: line == "READY")
        monitor = subprocess.Popen(
            ["/usr/bin/python3", "-c", script, str(fixture.pid), binary, gate],
            cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        read_until(monitor.stderr, lambda line: "listening to Skydive PID" in line)
        os.kill(fixture.pid, signal.SIGUSR1)
        read_until(fixture.stdout, lambda line: line == "DONE")
        gate.touch()
        output, errors = monitor.communicate(timeout=8)
        assert monitor.returncode == 3, errors
        assert "runtime event validation failed" in errors, errors
        assert "LLDB detach failed" not in errors, errors
        assert_pause_report(errors, extra_packets=1)
        assert not output, output
        for private in ("synthetic-private", "Mock response.", "marker paths",
                        "event type:", "update trace:", "computer.commands keys:"):
            assert private not in errors, errors
        os.kill(fixture.pid, signal.SIGUSR1)
        read_until(fixture.stdout, lambda line: line == "DONE")
        os.kill(fixture.pid, signal.SIGUSR2)
        assert fixture.wait(timeout=4) == 0
    finally:
        for child in (monitor, fixture):
            if child is not None and child.poll() is None:
                child.kill()
                child.wait(timeout=4)


def main():
    with tempfile.TemporaryDirectory(prefix="inkfall-test-") as directory:
        binary = Path(directory) / "mock_peer"
        subprocess.run(["clang", "-O0", "-g", str(ROOT / "tests/mock_peer.c"), "-o", str(binary)], check=True)
        check_invalid_stream(binary, Path(directory) / "release-invalid")
        print("invalid batch rejected without output, queued reply suppressed, peer resumed")
        fixture = subprocess.Popen([str(binary)], stdout=subprocess.PIPE, text=True, bufsize=1)
        monitor = None
        try:
            assert fixture.stdout.readline().strip() == "READY"
            watchdog_check = (
                "import sys; import inkfall as m; "
                "watchdog = m._start_watchdog(int(sys.argv[1])); "
                "assert watchdog.poll() is None; m._stop_watchdog(watchdog)"
            )
            subprocess.run(["/usr/bin/python3", "-c", watchdog_check, str(fixture.pid)],
                           cwd=str(ROOT), check=True, timeout=5)
            script = (
                "import signal, sys; from pathlib import Path; import inkfall as m; "
                "signal.signal(signal.SIGTERM, m._signal_stop); m._diagnose=True; "
                f"m._run({MOCK_ARGUMENTS})"
            )
            monitor = subprocess.Popen(["/usr/bin/python3", "-c", script, str(fixture.pid), str(binary)],
                                       cwd=str(ROOT), stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                       text=True, bufsize=1)
            read_until(monitor.stderr, lambda line: "listening to Skydive PID" in line)
            os.kill(fixture.pid, signal.SIGUSR1)
            result = read_until(monitor.stdout, lambda line: "assistant_response" in line)
            events = [json.loads(line) for line in result]
            assert [(event["type"], event["text"]) for event in events] == [
                ("assistant_delta", "Mock "),
                ("assistant_delta", "response."),
                ("assistant_response", "Mock response."),
            ], events
            ids = {event["id"] for event in events}
            assert len(ids) == 1, ids
            assert re.fullmatch(r"[0-9a-f]{32}-s0-c1", ids.pop()), events
            read_until(fixture.stdout, lambda line: "DONE" in line)
            monitor.send_signal(signal.SIGTERM)
            monitor.wait(timeout=8)
            assert monitor.returncode == 0, "monitor exited {}".format(monitor.returncode)
            normal_pauses = assert_pause_report(monitor.stderr.read())
            # The mock must still run after the debugger has detached.
            os.kill(fixture.pid, signal.SIGUSR1)
            read_until(fixture.stdout, lambda line: "DONE" in line)

            # Stall decoding until the peer has completed every callback. If
            # decoding runs before Continue, the peer cannot print DONE.
            gate = Path(directory) / "release-parser"
            slow_script = (
                "import signal, sys, time\n"
                "from pathlib import Path\n"
                "import inkfall as m\n"
                "gate = Path(sys.argv[3])\n"
                "original = m._process_event_bytes\n"
                "def slow(payload):\n"
                "    while not gate.exists():\n"
                "        time.sleep(0.01)\n"
                "    original(payload)\n"
                "m._process_event_bytes = slow\n"
                "signal.signal(signal.SIGTERM, m._signal_stop)\n"
                f"m._run({MOCK_ARGUMENTS})\n"
            )
            monitor = subprocess.Popen(
                ["/usr/bin/python3", "-c", slow_script, str(fixture.pid), str(binary), str(gate)],
                cwd=str(ROOT), stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)
            read_until(monitor.stderr, lambda line: "listening to Skydive PID" in line)
            os.kill(fixture.pid, signal.SIGUSR1)
            read_until(fixture.stdout, lambda line: "DONE" in line, timeout=4)
            assert not gate.exists()
            gate.touch()
            read_until(monitor.stdout, lambda line: "assistant_response" in line)
            monitor.send_signal(signal.SIGTERM)
            monitor.wait(timeout=8)
            assert monitor.returncode == 0, "slow monitor exited {}".format(monitor.returncode)
            parser_pauses = assert_pause_report(monitor.stderr.read())

            # Block actual JSONL and trace writes in their worker threads.
            # Both must be waiting while the peer finishes its callbacks.
            sink_gate = Path(directory) / "release-sinks"
            stdout_marker = Path(directory) / "stdout-waiting"
            stderr_marker = Path(directory) / "stderr-waiting"
            slow_sinks_script = (
                "import signal, sys, time\n"
                "from pathlib import Path\n"
                "import inkfall as m\n"
                "gate, out_marker, err_marker = map(Path, sys.argv[3:6])\n"
                "class SlowStream:\n"
                "    def __init__(self, wrapped, prefix, marker):\n"
                "        self.wrapped, self.prefix, self.marker = wrapped, prefix, marker\n"
                "    def write(self, value):\n"
                "        if value.startswith(self.prefix):\n"
                "            self.marker.touch()\n"
                "            while not gate.exists():\n"
                "                time.sleep(0.01)\n"
                "        return self.wrapped.write(value)\n"
                "    def flush(self):\n"
                "        return self.wrapped.flush()\n"
                "sys.stdout = SlowStream(sys.stdout, '{', out_marker)\n"
                "sys.stderr = SlowStream(sys.stderr, 'update trace:', err_marker)\n"
                "m._trace_updates = True\n"
                "signal.signal(signal.SIGTERM, m._signal_stop)\n"
                f"m._run({MOCK_ARGUMENTS})\n"
            )
            monitor = subprocess.Popen(
                ["/usr/bin/python3", "-c", slow_sinks_script, str(fixture.pid), str(binary),
                 str(sink_gate), str(stdout_marker), str(stderr_marker)],
                cwd=str(ROOT), stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)
            read_until(monitor.stderr, lambda line: "listening to Skydive PID" in line)
            os.kill(fixture.pid, signal.SIGUSR1)
            read_until(fixture.stdout, lambda line: "DONE" in line, timeout=4)
            wait_for_file(stdout_marker)
            wait_for_file(stderr_marker)
            assert not sink_gate.exists()
            sink_gate.touch()
            read_until(monitor.stdout, lambda line: "assistant_response" in line)
            monitor.send_signal(signal.SIGTERM)
            monitor.wait(timeout=8)
            assert monitor.returncode == 0, "sink monitor exited {}".format(monitor.returncode)
            sink_pauses = assert_pause_report(monitor.stderr.read())

            # With a one-packet queue and a blocked decoder, overflow must
            # detach the debugger and fail after the peer resumes.
            overflow_gate = Path(directory) / "release-overflow"
            overflow_script = (
                "import queue, signal, sys, time\n"
                "from pathlib import Path\n"
                "import inkfall as m\n"
                "gate = Path(sys.argv[3])\n"
                "m._raw_events = queue.Queue(maxsize=1)\n"
                "original = m._process_event_bytes\n"
                "def slow(payload):\n"
                "    while not gate.exists():\n"
                "        time.sleep(0.01)\n"
                "    original(payload)\n"
                "m._process_event_bytes = slow\n"
                "signal.signal(signal.SIGTERM, m._signal_stop)\n"
                "try:\n"
                f"    m._run({MOCK_ARGUMENTS})\n"
                "except RuntimeError:\n"
                "    sys.exit(3)\n"
            )
            monitor = subprocess.Popen(
                ["/usr/bin/python3", "-c", overflow_script, str(fixture.pid),
                 str(binary), str(overflow_gate)],
                cwd=str(ROOT), stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                text=True, bufsize=1)
            read_until(monitor.stderr, lambda line: "listening to Skydive PID" in line)
            os.kill(fixture.pid, signal.SIGUSR1)
            read_until(fixture.stdout, lambda line: "DONE" in line, timeout=4)
            overflow_gate.touch()
            monitor.wait(timeout=8)
            assert monitor.returncode == 3, "overflow monitor exited {}".format(monitor.returncode)
            overflow_stderr = monitor.stderr.read()
            assert "lost 1 captured events" in overflow_stderr, overflow_stderr

            # A watchdog that exits after arming must end capture and detach.
            dead_watchdog_script = (
                "import sys; from pathlib import Path; import inkfall as m\n"
                "from unittest.mock import Mock\n"
                "watchdog = Mock()\n"
                "watchdog.poll.side_effect = (None, 2)\n"
                "try:\n"
                f"    m._run({MOCK_ARGUMENTS}, watchdog=watchdog)\n"
                "except RuntimeError as error:\n"
                "    assert 'watchdog exited during capture' in str(error), error\n"
                "    sys.exit(3)\n"
            )
            monitor = subprocess.Popen(
                ["/usr/bin/python3", "-c", dead_watchdog_script, str(fixture.pid), str(binary)],
                cwd=str(ROOT), stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                text=True, bufsize=1)
            monitor.wait(timeout=8)
            watchdog_errors = monitor.stderr.read()
            assert monitor.returncode == 3, watchdog_errors
            assert "listening to Skydive PID" in watchdog_errors, watchdog_errors
            assert "LLDB detach failed" not in watchdog_errors, watchdog_errors
            os.kill(fixture.pid, signal.SIGUSR1)
            read_until(fixture.stdout, lambda line: "DONE" in line, timeout=4)
            print("mock attach, getter caller filtering, ordered capture, fast resume, and detach passed")
            for label, (count, maximum, p95_bound) in (
                    ("normal", normal_pauses), ("stalled parser", parser_pauses),
                    ("stalled JSONL and trace sinks", sink_pauses)):
                print("{}: {} pauses, max {:.3f} ms, p95 <= {:.3f} ms".format(
                    label, int(count), maximum, p95_bound))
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
