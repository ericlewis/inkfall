#!/usr/bin/python3
"""Exercise signature and process checks without requiring a running Skydive."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verification


class VerificationTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve() / "Test App" / "Skydive.app"
        self.app = self.root / "Contents/MacOS/Skydive"
        self.kit = self.root / "Contents/Frameworks/LiveKitWebRTC.framework"
        self.binary = self.kit / "Versions/A/LiveKitWebRTC"
        for path in (self.app, self.binary):
            path.parent.mkdir(parents=True)
            path.write_bytes(b"fixture")
        (self.kit / "Versions/Current").symlink_to("A")
        self.link = self.kit / "LiveKitWebRTC"
        self.link.symlink_to("Versions/Current/LiveKitWebRTC")
        check = patch("verification.subprocess.check_output", return_value=b"")
        self.run_tool = check.start()
        self.addCleanup(check.stop)

    @staticmethod
    def mapping(path):
        info = path.stat()
        return (b"ftxt\0D" + hex(info.st_dev).encode() + b"\0i" + str(info.st_ino).encode()
                + b"\0n" + os.fsencode(path) + b"\0\n")

    def test_requirements_bind_both_images_and_the_running_process(self):
        mappings = b"p42\0\n" + self.mapping(self.binary) + self.mapping(self.app)
        self.run_tool.side_effect = [b"", b"", b"", mappings]
        self.assertEqual(verification.verify_bundle(self.app), self.binary)
        verification.verify_running(42, self.app, self.binary)
        app, kit, pid, lsof = self.run_tool.call_args_list
        for call, target, identifier in (
                (app, self.root, "com.openai.sky.dive"),
                (kit, self.binary, "io.livekit.LiveKitWebRTC"),
                (pid, 42, "com.openai.sky.dive")):
            args = call.args[0]
            self.assertEqual(args[0], "/usr/bin/codesign")
            self.assertEqual(args[-1], str(target))
            for flag in ("--verify", "--strict", "--verbose" if target == 42 else "--deep"):
                self.assertIn(flag, args)
            self.assertEqual(args[-2], f'-R=identifier "{identifier}" and anchor apple generic '
                             'and certificate 1[field.1.2.840.113635.100.6.2.6] exists '
                             'and certificate leaf[field.1.2.840.113635.100.6.1.13] exists '
                             'and certificate leaf[subject.OU] = "2DC432GLL2"')
        self.assertEqual(lsof.args[0], ["/usr/sbin/lsof", "-a", "-nP", "-p", "42", "-d", "txt",
                                         "-F0fDin", str(self.app), str(self.binary)])
        for call in self.run_tool.call_args_list:
            self.assertGreater(call.kwargs["timeout"], 0)

    def test_codesign_failure_stops_at_the_failed_identity(self):
        # Exit 3 means a valid signature failed the supplied identity requirement.
        for stage in range(3):
            with self.subTest(stage=stage):
                self.run_tool.reset_mock()
                self.run_tool.side_effect = [b""] * stage + [subprocess.CalledProcessError(3, "codesign")]
                with self.assertRaisesRegex(RuntimeError, "signature"):
                    binary = verification.verify_bundle(self.app)
                    verification.verify_running(42, self.app, binary)
                self.assertEqual(self.run_tool.call_count, stage + 1)

    def test_rejects_noncanonical_app_and_escaping_framework(self):
        other = self.root.parent / "LiveKitWebRTC"
        other.write_bytes(b"other")
        self.link.unlink()
        self.link.symlink_to(other)
        with self.assertRaisesRegex(RuntimeError, "framework"):
            verification.verify_bundle(self.app)
        self.app.unlink()
        self.app.symlink_to(other)
        with self.assertRaisesRegex(RuntimeError, "canonical"):
            verification.verify_bundle(self.app)

    def test_incomplete_wrong_or_ambiguous_process_evidence_fails(self):
        app, kit = self.mapping(self.app), self.mapping(self.binary)
        pid = b"p42\0\n"
        for evidence in (b"", pid + app, pid + app * 2, pid + app + kit * 2,
                         b"p24\0\n" + app + kit, pid + app + kit[:-1],
                         pid + app + kit.replace(b"ftxt", b"f1"),
                         pid + app + kit.replace(b"D0x", b"D0x9"),
                         pid + app + kit.replace(os.fsencode(self.binary), b"/different"),
                         FileNotFoundError(), subprocess.TimeoutExpired("lsof", 10)):
            with self.subTest(evidence=evidence):
                self.run_tool.side_effect = [b"", evidence]
                with self.assertRaisesRegex(RuntimeError, "process mappings"):
                    verification.verify_running(42, self.app, self.binary)

    def test_replaced_file_at_the_same_path_fails(self):
        self.run_tool.side_effect = [b"", b"p42\0\n" + self.mapping(self.app) + self.mapping(self.binary)]
        self.binary.rename(self.binary.with_suffix(".old"))
        self.binary.write_bytes(b"replacement")
        with self.assertRaisesRegex(RuntimeError, "process mappings"):
            verification.verify_running(42, self.app, self.binary)


if __name__ == "__main__":
    unittest.main()
