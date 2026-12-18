#!/usr/bin/python3
"""End an Inkfall tap if its target stays stopped under the debugger.

Run this as a separate process before attaching LLDB. The watchdog reads only
process status and start time; it never reads Skydive events or response text.
"""

import argparse
import os
import signal
import subprocess
import sys
import time


POLL_SECONDS = 0.2
TERM_GRACE_SECONDS = 1.0


def _snapshot(pid):
    """Return (state, start time) for a PID, or None after it exits."""
    result = subprocess.run(
        ["/bin/ps", "-o", "stat=", "-o", "lstart=", "-p", str(pid)],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
        timeout=1,
    )
    if result.returncode or not result.stdout.strip():
        return None
    fields = result.stdout.strip().split(None, 1)
    if len(fields) != 2:
        raise RuntimeError("could not read process start time")
    return fields[0], fields[1].strip()


def _still_same_process(pid, started):
    snapshot = _snapshot(pid)
    return snapshot is not None and snapshot[1] == started and snapshot[0][0] != "Z"


def _signal_same_process(pid, started, signum):
    if not _still_same_process(pid, started):
        return False
    try:
        os.kill(pid, signum)
    except ProcessLookupError:
        return False
    return True


def watch(tap_pid, target_pid, stall_seconds=5.0, ready_fd=None):
    """Return 1 after a stall response, 0 when either process exits normally."""
    if ready_fd is not None and ready_fd < 3:
        raise ValueError("ready FD must be at least 3")
    try:
        if tap_pid <= 0 or target_pid <= 0 or tap_pid == target_pid or tap_pid == os.getpid():
            raise ValueError("tap and target must have distinct, positive PIDs")
        if stall_seconds <= 0:
            raise ValueError("stall threshold must be positive")

        tap = _snapshot(tap_pid)
        target = _snapshot(target_pid)
        if (tap is None or target is None or tap[0][0] == "Z" or target[0][0] == "Z"):
            return 0
        if ready_fd is not None:
            if os.write(ready_fd, b"R") != 1:
                raise RuntimeError("could not send ready signal")
    finally:
        if ready_fd is not None:
            os.close(ready_fd)

    tap_started = tap[1]
    target_started = target[1]
    stopped_since = None
    tripped = False

    while True:
        if not _still_same_process(tap_pid, tap_started):
            return int(tripped)
        current = _snapshot(target_pid)
        if current is None or current[1] != target_started or current[0][0] == "Z":
            return int(tripped)
        if current[0][0] == "T":
            now = time.monotonic()
            if stopped_since is None:
                stopped_since = now
            elif now - stopped_since >= stall_seconds:
                if not _signal_same_process(tap_pid, tap_started, signal.SIGTERM):
                    return 0
                tripped = True
                deadline = time.monotonic() + TERM_GRACE_SECONDS
                while time.monotonic() < deadline:
                    if not _still_same_process(tap_pid, tap_started):
                        return 1
                    current = _snapshot(target_pid)
                    if current is None or current[1] != target_started or current[0][0] == "Z":
                        return 1
                    if current[0][0] != "T":
                        stopped_since = None
                        break
                    time.sleep(POLL_SECONDS)
                else:
                    current = _snapshot(target_pid)
                    if (current is not None and current[1] == target_started
                            and current[0][0] == "T"):
                        _signal_same_process(tap_pid, tap_started, signal.SIGKILL)
                        return 1
                    stopped_since = None
        else:
            stopped_since = None
        time.sleep(POLL_SECONDS)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tap-pid", type=int, required=True)
    parser.add_argument("--target-pid", type=int, required=True)
    parser.add_argument("--stall-seconds", type=float, default=5.0)
    parser.add_argument("--ready-fd", type=int,
                        help="write one byte after process checks, then close this inherited FD")
    args = parser.parse_args()
    try:
        return watch(args.tap_pid, args.target_pid, args.stall_seconds, args.ready_fd)
    except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired) as error:
        print("inkfall watchdog: {}".format(error), file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
