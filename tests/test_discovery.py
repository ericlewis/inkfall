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
    protocol = b"\0computer.commands\0command_id\0text1\0upsert_tasks\0spoken_summary\0"
    app.data[-len(protocol):] = protocol
    app.refs[app.base + 40] = "_objc_retain"
    app.put(offset, 0xaa0303f3, 0xaa1303e0,  # x3 -> x19 -> x0
            0x94000016, 0xaa0003f3,         # BL objc_retain, MOV x19, x0
            0xaa1303e0, 0x94000003, 0xd65f03c0)  # MOV x0, x19, BL helper, RET
    app.put(offset + 32, 0xaa0003f5, 0x54000040,  # MOV x21, x0 / B.eq to restore
            0xd2800000, 0xaa1503e0,              # MOV x0, #0 / MOV x0, x21
            0x94000004, 0xd65f03c0)              # BL data stub, RET
    app.put(offset + 64, 0x90000001, 0xf9400421,   # selector in x1
            0x90000010, 0xf9400a10, 0xd61f0200)  # _objc_msgSend via x16
    app.put(offset + 96, 0x90000010, 0xf9401610, 0xd61f0200)  # _objc_retain
    return app


def framework(offset):
    kit = Image(0, offset, GETTER)
    kit.put(offset, 0xaa0003e8,             # MOV x8, x0
            0x90000009, 0xf9400d20,         # NSData
            0xf9400508, 0xf9400109,         # buffer -> x8, storage -> x9
            0xb40000a9,                     # CBZ x9, empty
            0xf9400929, 0xf940050a,         # base -> x9, offset -> x10
            0x8b0a0122,                     # ADD x2, x9, x10
            0x14000002, 0xd2800002,         # B length / empty: MOV x2, #0
            0xf9400903,                     # length: LDR x3, [x8, #16]
            0x90000008, 0xf9401101,         # dataWithBytes:length:
            0x14000002)                     # B _objc_msgSend stub
    kit.put(offset + 64, 0x90000010, 0xf9400a10, 0xd61f0200)
    return kit


class DiscoveryTests(unittest.TestCase):
    def test_protocol_drift_blocks_discovery_even_when_hooks_match(self):
        app = peer(256)
        app.data = app.data.replace(b"text1", b"other")
        with patch.object(discovery, "_Image", side_effect=[app, framework(128)]):
            with self.assertRaisesRegex(RuntimeError, "missing Skydive event marker"):
                discovery.resolve("app", "kit")

    def test_requires_one_well_formed_nonzero_image_uuid(self):
        good = "12345678-9abc-def0-1234-56789abcdef0"
        for uid in ("", "-" * 36, "00000000-0000-0000-0000-000000000000", good + "\n" + good):
            with self.subTest(uid=uid), patch.object(discovery, "_text_base", return_value=(0, 0)), \
                    patch("subprocess.check_output", return_value=uid):
                with self.assertRaisesRegex(RuntimeError, "image UUID"):
                    discovery._Image(Mock())

    def test_independently_moved_getter_and_caller(self):
        for app, kit in ((256, 512), (712, 128)):
            with patch.object(discovery, "_Image", side_effect=[peer(app), framework(kit)]):
                plan = discovery.resolve("app", "kit")
            self.assertEqual((plan.caller_offset, plan.getter_offset), (app + 52, kit + 56))

    def test_accepts_direct_forwarding_and_moved_fields(self):
        app = peer(256)
        app.put(256, 0xaa0303e0, 0x9400000f, 0xd65f03c0)  # MOV x0, x3 / BL data / RET
        self.assertEqual(discovery._receive_return(app), app.base + 264)
        kit = framework(128)
        struct.pack_into("<II", kit.data, 128 + 28, 0xf940050b, 0x8b0b0122)  # offset in x11
        struct.pack_into("<I", kit.data, 128 + 44, 0xf9401503)  # LDR x3, [x8, #40]
        self.assertEqual(discovery._getter_dispatch(kit), 128 + 56)

    def test_missing_or_duplicate_receive_site(self):
        for count, code in ((0, [0xd65f03c0]), (2, [0x94000008, 0x94000007])):
            app = peer(256)
            app.put(288, *code)  # RET alone or two calls to the same data stub
            with self.assertRaisesRegex(RuntimeError, f"receive-path call to data, found {count}"):
                discovery._receive_return(app)

    def test_rejects_unverified_receive_paths(self):
        for offset, words in (
                (0, (0xaa0203f3,)),   # forwards the channel instead of the data buffer
                (8, (0x94000017,)),   # unknown call clobbers x0
                (20, (0x94000003, 0x94000002)),  # helper invoked twice
                (32, (0xaa0103f5,)),  # copies x1 rather than x0
                (36, (0x54ffffe0,)),  # backward branch
                (40, (0xd2800015,)),  # one path clears the saved receiver
                (40, (0xd61f0200,)),  # unsupported indirect branch
                (44, (0xaa1f03e0,)),  # sends data to nil
                (52, (0x17ffffff,)),  # jump back to data with its result as receiver
                (64, (0x9000001e, 0xf94007c1)),  # selector page clobbers LR
                (72, (0x90000000, 0xf9400810))):  # stub clobbers x0
            with self.subTest(offset=offset, words=words):
                app = peer(256)
                struct.pack_into(f"<{len(words)}I", app.data, 256 + offset, *words)
                with self.assertRaises(RuntimeError):
                    discovery._receive_return(app)

    def test_rejects_unverified_getter_paths(self):
        for offset, words in (
                (0, (0xaa0003fe,)),    # MOV x30, x0 clobbers LR
                (4, (0x90000008, 0xf9400d00)),  # class page clobbers saved buffer
                (12, (0xd63f0200,)),   # BLR x16 clobbers LR
                (20, (0xb40000c9,)),   # CBZ skips the zeroing instruction
                (20, (0xb40000bf,)),   # CBZ xzr
                (28, (0xf940052a,)),   # offset loaded from wrong base
                (32, (0x8b0a0121,)),   # ADD to x1
                (32, (0x8b1f03e2,)),   # ADD x2, xzr, xzr
                (36, (0x14000001,)),   # B to zeroing instruction
                (40, (0xd2800022,)),   # empty path sets x2 to one
                (44, (0xf9400904,)),   # LDR into x4
                (44, (0xf9400be3,)),   # length from SP
                (44, (0xf9400503,)),   # length aliases byte offset
                (48, (0x90000002, 0xf9401041)),  # selector page clobbers pointer
                (48, (0x9000001e, 0xf94013c1)),  # selector page clobbers LR
                (52, (0xf9400501,)),   # wrong selector
                (56, (0x94000002,)),   # BL instead of B
                (64, (0x9000001e, 0xf9400bd0))):  # stub clobbers LR
            with self.subTest(offset=offset, words=words):
                kit = framework(128)
                struct.pack_into(f"<{len(words)}I", kit.data, 128 + offset, *words)
                with self.assertRaises(RuntimeError):
                    discovery._getter_dispatch(kit)


class CaptureGuardTests(unittest.TestCase):
    @staticmethod
    def cancel(*args):
        inkfall._signal_stop(0, None)

    def test_discover_verifies_a_different_build_without_attaching(self):
        with tempfile.TemporaryDirectory() as temp:
            bundle = Path(temp).resolve() / "Skydive.app"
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
                    patch.object(inkfall, "verify_bundle", return_value=framework_path) as signatures, \
                    patch.object(inkfall, "resolve", return_value=plan), \
                    patch.object(inkfall, "_start_watchdog") as arm, patch.object(inkfall, "_run") as run:
                self.assertEqual(inkfall.main(), 0)
                report = json.loads(out.getvalue())
                signatures.assert_called_once_with(exe)
                self.assertEqual(report["build"], "new")
                self.assertTrue(report["signatures_verified"] and report["hooks_verified"])
                self.assertEqual(report["runtime_events"], "unchecked")
                self.assertEqual(report["getter_offset"], "0x20")
                arm.assert_not_called()
                run.assert_not_called()
            identity = inkfall._image_pair(exe)
            with patch.object(inkfall, "_executable_path", return_value=exe), \
                    patch.object(inkfall, "verify_running"):
                inkfall._check_running(42, exe, plan, identity)
                exe.write_bytes(b"changed after discovery")
                with self.assertRaisesRegex(RuntimeError, "changed before attachment"):
                    inkfall._check_running(42, exe, plan, identity)

    def test_preflight_failure_cannot_reach_debugger(self):
        for stage in ("verify_bundle", "resolve"):
            with self.subTest(stage=stage), patch.object(sys, "argv", ["inkfall.py", "--unsafe-live"]), \
                    patch("signal.signal"), patch("sys.stderr", new_callable=io.StringIO), \
                    patch.object(inkfall, "_discover_pid", return_value=42), \
                    patch.object(inkfall, "_executable_path"), patch.object(inkfall, "_image_pair"), \
                    patch.object(inkfall, "_bundle_info"), patch.object(inkfall, "verify_bundle") as sign, \
                    patch.object(inkfall, "resolve") as resolve, patch.object(inkfall, "_run") as run, \
                    patch.object(inkfall, "_start_watchdog") as guard:
                (sign if stage == "verify_bundle" else resolve).side_effect = RuntimeError(stage)
                self.assertEqual(inkfall.main(), 1)
                run.assert_not_called()
                guard.assert_not_called()

    def test_pid_verification_failure_never_attaches(self):
        with patch.object(inkfall, "_lldb", create=True) as lldb, \
                patch.object(inkfall, "_load_lldb"), patch.object(inkfall, "_stop", False), \
                patch.object(inkfall, "verify_running", side_effect=RuntimeError("mapping failed")):
            target = lldb.SBDebugger.Create.return_value.CreateTarget.return_value
            guard = Mock()
            guard.poll.return_value = None
            with self.assertRaisesRegex(RuntimeError, "mapping failed"):
                inkfall._run(42, Path("app"), plan=Mock(), watchdog=guard)
            target.AttachToProcessWithID.assert_not_called()

    def test_cancel_during_discovery_never_arms_watchdog(self):
        with patch.object(sys, "argv", ["inkfall.py", "--unsafe-live", "--pid", "42"]), \
                patch("signal.signal"), patch.object(inkfall, "_stop", False), \
                patch.object(inkfall, "_executable_path"), \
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

    def test_other_callers_and_out_of_range_lengths_never_read_memory(self):
        for registers in ({"lr": 99}, {"lr": 1, "x3": 0},
                          {"lr": 1, "x3": inkfall.MAX_EVENT_BYTES + 1}):
            frame = Mock()
            frame.FindRegister.side_effect = lambda name: Mock(
                GetValueAsUnsigned=Mock(return_value=registers[name]))
            self.assertIsNone(inkfall._capture_event_bytes(frame, 1))
            frame.GetThread.assert_not_called()

    def test_missing_registers_or_null_nonempty_buffer_fail_closed(self):
        for registers in ({}, {"lr": 1}, {"lr": 1, "x3": 4, "x2": 0}):
            frame = Mock()
            frame.FindRegister.side_effect = lambda name: Mock(
                GetValueAsUnsigned=lambda default: registers.get(name, default))
            with self.assertRaises(ValueError):
                inkfall._capture_event_bytes(frame, 1)
            frame.GetThread.assert_not_called()


if __name__ == "__main__":
    unittest.main()
