#!/usr/bin/python3
"""Exercise the independent stall watchdog without attaching to Skydive."""

import os
from pathlib import Path
import select
import signal
import subprocess
import sys
import time
import unittest


WATCHDOG = Path(__file__).resolve().parents[1] / "watchdog.py"


class WatchdogTests(unittest.TestCase):
    def setUp(self):
        self.processes = []
        self.addCleanup(self.cleanup_processes)

    def spawn_sleep(self):
        process = subprocess.Popen(["/bin/sleep", "30"],
                                   stdin=subprocess.DEVNULL,
                                   stdout=subprocess.DEVNULL,
                                   stderr=subprocess.DEVNULL)
        self.processes.append(process)
        return process

    def spawn_watchdog(self, tap, target, stall_seconds=0.4, ready_fd=None):
        command = [sys.executable, str(WATCHDOG), "--tap-pid", str(tap.pid),
                   "--target-pid", str(target.pid), "--stall-seconds", str(stall_seconds)]
        if ready_fd is not None:
            command.extend(["--ready-fd", str(ready_fd)])
        process = subprocess.Popen(
            command,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            pass_fds=() if ready_fd is None else (ready_fd,),
            text=True,
        )
        self.processes.append(process)
        return process

    def spawn_term_ignoring_tap(self):
        process = subprocess.Popen(
            [sys.executable, "-c",
             "import signal, time; "
             "signal.signal(signal.SIGTERM, signal.SIG_IGN); "
             "print('ready', flush=True); time.sleep(30)"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
        )
        self.processes.append(process)
        self.assertEqual(process.stdout.readline().strip(), "ready")
        return process

    def spawn_resuming_tap(self, target):
        script = (
            "import os, signal, sys, time\n"
            "def on_term(signum, frame):\n"
            "    os.kill(int(sys.argv[1]), signal.SIGCONT)\n"
            "    time.sleep(2)\n"
            "    sys.exit(0)\n"
            "signal.signal(signal.SIGTERM, on_term)\n"
            "print('ready', flush=True)\n"
            "time.sleep(30)\n"
        )
        process = subprocess.Popen(
            [sys.executable, "-c", script, str(target.pid)],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
        )
        self.processes.append(process)
        self.assertEqual(process.stdout.readline().strip(), "ready")
        return process

    def cleanup_processes(self):
        for process in reversed(self.processes):
            if process.poll() is None:
                try:
                    os.kill(process.pid, signal.SIGCONT)
                    process.terminate()
                    process.wait(timeout=2)
                except (ProcessLookupError, subprocess.TimeoutExpired):
                    process.kill()
                    process.wait(timeout=2)
            if process.stderr is not None:
                process.stderr.close()
            if process.stdout is not None:
                process.stdout.close()

    def test_stopped_target_ends_tap_and_watchdog_exits(self):
        tap = self.spawn_sleep()
        target = self.spawn_sleep()
        watchdog = self.spawn_watchdog(tap, target)

        os.kill(target.pid, signal.SIGSTOP)
        self.assertEqual(tap.wait(timeout=4), -signal.SIGTERM)
        self.assertEqual(watchdog.wait(timeout=2), 1, watchdog.stderr.read())
        self.assertIsNone(target.poll())

    def test_unresponsive_tap_is_killed_after_term_grace(self):
        tap = self.spawn_term_ignoring_tap()
        target = self.spawn_sleep()
        watchdog = self.spawn_watchdog(tap, target)

        os.kill(target.pid, signal.SIGSTOP)
        self.assertEqual(tap.wait(timeout=4), -signal.SIGKILL)
        self.assertEqual(watchdog.wait(timeout=2), 1, watchdog.stderr.read())
        self.assertIsNone(target.poll())

    def test_resumed_target_allows_tap_to_finish_draining(self):
        target = self.spawn_sleep()
        tap = self.spawn_resuming_tap(target)
        watchdog = self.spawn_watchdog(tap, target)

        os.kill(target.pid, signal.SIGSTOP)
        self.assertEqual(tap.wait(timeout=6), 0)
        self.assertEqual(watchdog.wait(timeout=2), 1, watchdog.stderr.read())
        self.assertIsNone(target.poll())

    def test_running_target_does_not_end_tap(self):
        tap = self.spawn_sleep()
        target = self.spawn_sleep()
        watchdog = self.spawn_watchdog(tap, target)

        time.sleep(0.8)
        self.assertIsNone(tap.poll())
        self.assertIsNone(target.poll())
        tap.terminate()
        tap.wait(timeout=2)
        self.assertEqual(watchdog.wait(timeout=2), 0, watchdog.stderr.read())

    def test_brief_stop_resets_stall_clock(self):
        tap = self.spawn_sleep()
        target = self.spawn_sleep()
        watchdog = self.spawn_watchdog(tap, target)

        os.kill(target.pid, signal.SIGSTOP)
        time.sleep(0.2)
        os.kill(target.pid, signal.SIGCONT)
        time.sleep(0.6)
        self.assertIsNone(tap.poll())
        tap.terminate()
        tap.wait(timeout=2)
        self.assertEqual(watchdog.wait(timeout=2), 0, watchdog.stderr.read())

    def test_ready_signal_after_valid_snapshots(self):
        tap = self.spawn_sleep()
        target = self.spawn_sleep()
        read_fd, write_fd = os.pipe()
        try:
            watchdog = self.spawn_watchdog(tap, target, ready_fd=write_fd)
            os.close(write_fd)
            write_fd = None
            self.assertTrue(select.select([read_fd], [], [], 2)[0])
            self.assertEqual(os.read(read_fd, 1), b"R")
            self.assertEqual(os.read(read_fd, 1), b"")
            self.assertIsNone(watchdog.poll())
            tap.terminate()
            tap.wait(timeout=2)
            self.assertEqual(watchdog.wait(timeout=2), 0, watchdog.stderr.read())
        finally:
            os.close(read_fd)
            if write_fd is not None:
                os.close(write_fd)

    def test_missing_target_closes_ready_fd_without_signal(self):
        tap = self.spawn_sleep()
        target = self.spawn_sleep()
        target.terminate()
        target.wait(timeout=2)
        read_fd, write_fd = os.pipe()
        try:
            watchdog = self.spawn_watchdog(tap, target, ready_fd=write_fd)
            os.close(write_fd)
            write_fd = None
            self.assertTrue(select.select([read_fd], [], [], 2)[0])
            self.assertEqual(os.read(read_fd, 1), b"")
            self.assertEqual(watchdog.wait(timeout=2), 0, watchdog.stderr.read())
            self.assertIsNone(tap.poll())
        finally:
            os.close(read_fd)
            if write_fd is not None:
                os.close(write_fd)


if __name__ == "__main__":
    unittest.main()
