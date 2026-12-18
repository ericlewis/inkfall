#!/usr/bin/python3
"""Check ARM64 discovery and capture guards without Xcode, a target, or LLDB."""

import io
import json
from pathlib import Path
import plistlib
import struct
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import discovery
import inkfall


DELEGATE = "_TtC18SkydiveTransceiver15TransceiverPeer dataChannel:didReceiveMessageWithBuffer:"
GETTER = "LKRTCDataBuffer data"


class Image(discovery._Image):
    """Synthetic function bounds and bindings, with real instruction decoding."""

    def __init__(self, base, offset, method):
        self.base, self.length = base, 4096
        self.data = bytearray(self.length)
        self.uuid = method
        self.methods = [(hex(base + offset), method)]
        self.ends = {}
        self.refs = {base + 8: '"data"', base + 16: '_objc_msgSend',
                     base + 24: '_OBJC_CLASS_$_NSData', base + 32: '"dataWithBytes:length:"'}

    def put(self, offset, *words):
        struct.pack_into(f"<{len(words)}I", self.data, offset, *words)
        self.ends[self.base + offset] = self.base + offset + len(words) * 4


def peer(offset):
    app = Image(0x100000000, offset, DELEGATE)
    app.put(offset, 0x94000008)  # BL helper
    app.put(offset + 32, 0x94000008, 0xd65f03c0)  # BL data stub, RET
    app.put(offset + 64, 0x90000008, 0xf9400501,   # selector in x1
            0x90000010, 0xf9400a10, 0xd61f0200)  # _objc_msgSend via x16
    return app


def framework(offset):
    kit = Image(0, offset, GETTER)
    kit.put(offset, 0x90000008, 0xf9400d00,  # NSData
            0xb4000069, 0x8b0a0122,         # CBZ x9, empty / ADD x2, x9, x10
            0x14000002, 0xd2800002,         # B length / empty: MOV x2, #0
            0xf9400903,                     # length: LDR x3, [x8, #16]
            0x90000008, 0xf9401101,         # dataWithBytes:length:
            0x14000007)                     # B _objc_msgSend stub
    kit.put(offset + 64, 0x90000010, 0xf9400a10, 0xd61f0200)
    return kit


class DiscoveryTests(unittest.TestCase):
    def test_independently_moved_getter_and_caller(self):
        for app, kit in ((256, 512), (712, 128)):
            with patch.object(discovery, "_Image", side_effect=[peer(app), framework(kit)]):
                plan = discovery.resolve("app", "kit")
            self.assertEqual((plan.caller_offset, plan.getter_offset), (app + 36, kit + 36))

    def test_missing_or_duplicate_receive_site(self):
        for count, code in ((0, [0xd65f03c0]), (2, [0x94000008, 0x94000007])):
            app = peer(256)
            app.put(288, *code)  # RET alone or two calls to the same data stub
            with self.assertRaisesRegex(RuntimeError, f"receive-path call to data, found {count}"):
                discovery._receive_return(app)

    def test_rejects_unverified_getter_paths(self):
        for offset, instruction in (
                (8, 0xb4000089),   # CBZ skips the zeroing instruction
                (12, 0x8b0a0121),  # ADD to x1
                (16, 0x14000001),  # B to zeroing instruction
                (16, 0xd63f0200),  # BLR x16 clobbers LR
                (16, 0xaa0503e2),  # MOV x2, x5 overwrites the pointer
                (20, 0xd2800022),  # empty path sets x2 to one
                (24, 0xf9400904),  # LDR into x4
                (32, 0xf9400501),  # wrong selector
                (36, 0x94000007)):  # BL instead of B
            with self.subTest(offset=offset, instruction=hex(instruction)):
                kit = framework(128)
                struct.pack_into("<I", kit.data, 128 + offset, instruction)
                with self.assertRaises(RuntimeError):
                    discovery._getter_dispatch(kit)


class CaptureGuardTests(unittest.TestCase):
    @staticmethod
    def cancel(*args):
        inkfall._signal_stop(0, None)

    def test_discover_reports_unpinned_candidate_without_enabling_live_attach(self):
        with tempfile.TemporaryDirectory() as temp:
            bundle = Path(temp) / "Skydive.app"
            exe = bundle / "Contents/MacOS/Skydive"
            exe.parent.mkdir(parents=True)
            exe.write_bytes(b"fixture")
            framework_path = inkfall._framework_path(exe)
            framework_path.parent.mkdir(parents=True)
            framework_path.write_bytes(b"fixture")
            (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps({
                "CFBundleIdentifier": "com.openai.sky.dive", "CFBundleVersion": "new",
            }))
            plan = discovery.CapturePlan("app", "framework", 32, 64, framework_path)
            with patch.object(sys, "argv", ["inkfall.py", "--discover", str(bundle)]), \
                    patch("signal.signal"), patch("sys.stdout", new_callable=io.StringIO) as out, \
                    patch.object(inkfall, "resolve", return_value=plan), \
                    patch.object(inkfall, "_start_watchdog") as arm, patch.object(inkfall, "_run") as run:
                self.assertEqual(inkfall.main(), 0)
                report = json.loads(out.getvalue())
                self.assertFalse(report["matches_live_pins"])
                self.assertEqual(report["getter_offset"], "0x20")
                arm.assert_not_called()
                run.assert_not_called()
            with patch.object(inkfall, "_executable_path", return_value=exe):
                with self.assertRaisesRegex(RuntimeError, "unsupported Skydive build"):
                    inkfall._verify_process(42)

    def test_cancel_during_discovery_never_arms_watchdog(self):
        with patch.object(sys, "argv", ["inkfall.py", "--unsafe-live", "--pid", "42"]), \
                patch("signal.signal"), patch.object(inkfall, "_stop", False), \
                patch.object(inkfall, "_verify_process"), \
                patch.object(inkfall, "_discover_plan", side_effect=self.cancel), \
                patch.object(inkfall, "_start_watchdog") as arm, patch.object(inkfall, "_run") as run:
            self.assertEqual(inkfall.main(), 0)
            arm.assert_not_called()
            run.assert_not_called()

    def test_cancellation_or_watchdog_exit_during_lldb_setup_prevents_attach(self):
        for cancelled in (True, False):
            with patch.object(inkfall, "_lldb", create=True) as lldb, \
                    patch.object(inkfall, "_load_lldb") as load, patch.object(inkfall, "_stop", False):
                target = lldb.SBDebugger.Create.return_value.CreateTarget.return_value
                guard = Mock()
                guard.poll.return_value = None if cancelled else 2
                if cancelled:
                    load.side_effect = self.cancel
                    inkfall._run(42, "app", plan=Mock(), watchdog=guard)
                else:
                    with self.assertRaisesRegex(RuntimeError, "watchdog exited before attach"):
                        inkfall._run(42, "app", plan=Mock(), watchdog=guard)
                target.AttachToProcessWithID.assert_not_called()
                lldb.SBDebugger.Terminate.assert_called_once()

    def test_invalid_caller_length_or_pointer_never_reads_memory(self):
        for registers in ({"lr": 99}, {"lr": 1, "x3": 0},
                          {"lr": 1, "x3": inkfall.MAX_EVENT_BYTES + 1},
                          {"lr": 1, "x3": 4, "x2": 0}):
            frame = Mock()
            frame.FindRegister.side_effect = lambda name: Mock(
                GetValueAsUnsigned=Mock(return_value=registers[name]))
            self.assertIsNone(inkfall._capture_event_bytes(frame, 1))
            frame.GetThread.assert_not_called()


if __name__ == "__main__":
    unittest.main()
