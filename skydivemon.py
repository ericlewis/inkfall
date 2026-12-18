#!/usr/bin/python3
"""Read Skydive's text1 response commands with a pinned LLDB breakpoint.

Stdout contains assistant_delta and assistant_response JSON lines. Diagnostics
go to stderr. The app bundle and on-disk data are never modified.
"""

import argparse
from collections import deque
import ctypes
import hashlib
import json
import queue
import plistlib
import re
import signal
import struct
import subprocess
import sys
import threading
from pathlib import Path


APP_SHA256 = "1d88c39b3933e46e785f795099e91bcd0ac0dd39a18489d3a60d681844266493"
WEBRTC_SHA256 = "3e8fa445b99e471aee1fba93605010a960dd4dc63a07ca0ea54e499d725dd17b"
APP_UUID = "3B000574FA693903917C3B52D1965A80"
WEBRTC_UUID = "15DB18B42AF6A7E995C76F75FABD257A"
APP_VERSION = "1002552"
APP_COMMIT = "9e02b9abfd07fe04508ab8e1376fb203496cfede"
CALLBACK_OFFSET = 0xBD1278  # TransceiverPeer dataChannel:didReceiveMessageWithBuffer:
MAX_EVENT_BYTES = 256 * 1024

_stop = False
_diagnose = False
_seen_types = set()
_seen_errors = set()
_marker = None
_diagnose_schema = False
_reported_commands = False
_output = queue.Queue(maxsize=64)
_dropped_output = 0
_lost_final = 0
_output_broken = False
_command_history = deque(maxlen=512)
_id_tokens = {}


def _emit(event):
    """Queue output without waiting while the Skydive receive thread is stopped."""
    global _dropped_output, _lost_final, _stop
    try:
        _output.put_nowait(event)
    except queue.Full:
        if event is None:
            return
        if event.get("type") == "assistant_delta":
            _dropped_output += 1
        else:
            _lost_final += 1
            _stop = True


def _write_output():
    global _stop, _output_broken
    while True:
        event = _output.get()
        if event is None:
            return
        try:
            print(json.dumps(event, ensure_ascii=False), flush=True)
        except Exception:
            _output_broken = True
            _stop = True
            return


def _safe_field(name):
    if isinstance(name, str) and re.fullmatch(r"[A-Za-z_][A-Za-z0-9_.-]{0,63}", name):
        return name
    return "<other-key>"


def _safe_enum(value):
    if isinstance(value, str) and re.fullmatch(r"[A-Za-z_][A-Za-z0-9_.-]{0,63}", value):
        return value
    return None


def _id_token(value):
    if not isinstance(value, (str, int)):
        return None
    key = (type(value).__name__, value)
    if key not in _id_tokens:
        if len(_id_tokens) >= 1024:
            _id_tokens.clear()
            _command_history.clear()
        _id_tokens[key] = len(_id_tokens) + 1
    return _id_tokens[key]


def _command_summary(update):
    if not isinstance(update, dict):
        return None
    command = update.get("command")
    command = command if isinstance(command, dict) else {}
    command_id = update.get("command_id")
    append = update.get("append")
    text = command.get("text")
    return {
        "id_token": _id_token(command_id),
        "op": _safe_enum(update.get("op")),
        "command_type": _safe_enum(command.get("type")),
        "tool": _safe_enum(command.get("tool")),
        "append_length": len(append) if isinstance(append, str) else None,
        "text_length": len(text) if isinstance(text, str) else None,
    }


class ResponseAssembler:
    """Accept only confirmed text1 ink commands, keyed by command_id."""

    def __init__(self):
        self.session = 0
        self.next_id = 0
        self.ids = {}
        self.active = {}
        self.completed = set()

    def _id(self, command_id):
        if command_id not in self.ids:
            self.next_id += 1
            self.ids[command_id] = "s{}-c{}".format(self.session, self.next_id)
        return self.ids[command_id]

    def feed(self, event):
        kind = event.get("type")
        if kind == "session.created":
            self.session += 1
            self.next_id = 0
            self.ids.clear()
            self.active.clear()
            self.completed.clear()
            return []
        if kind == "session.closed":
            self.active.clear()
            return []
        if kind != "computer.commands":
            return []
        updates = event.get("updates")
        if not isinstance(updates, list):
            return []
        emitted = []
        for update in updates:
            if not isinstance(update, dict):
                continue
            command_id = update.get("command_id")
            if not isinstance(command_id, (str, int)) or isinstance(command_id, bool):
                continue
            key = (type(command_id).__name__, command_id)
            op = update.get("op")
            if op == "cancelled":
                self.active.pop(key, None)
                self.completed.add(key)
                continue
            if key in self.completed:
                continue
            if op == "begin":
                self.active[key] = {"type": None, "tool": None, "fragments": [], "emitted": 0}
            state = self.active.setdefault(key, {"type": None, "tool": None,
                                                  "fragments": [], "emitted": 0})
            command = update.get("command")
            command = command if isinstance(command, dict) else {}
            preview = update.get("inkPreview")
            preview = preview if isinstance(preview, dict) else {}
            if update.get("command_type") == "computer.ink" or command.get("type") == "computer.ink":
                state["type"] = "computer.ink"
            if (state["type"] == "computer.ink"
                    and (preview.get("tool") == "text1" or
                         (command.get("type") == "computer.ink" and command.get("tool") == "text1"))):
                state["tool"] = "text1"
            append = update.get("append")
            if isinstance(append, str) and append:
                state["fragments"].append(append)
            if op != "ready":
                continue
            text = command.get("text")
            if (command.get("type") != "computer.ink" or command.get("tool") != "text1"
                    or not isinstance(text, str) or not text.strip()):
                self.active.pop(key, None)
                continue
            # Unconfirmed append data can be released only after comparison
            # with the complete, verified text1 command.
            if state["fragments"] and text.startswith("".join(state["fragments"])):
                for fragment in state["fragments"][state["emitted"]:]:
                    emitted.append({"type": "assistant_delta", "id": self._id(key), "text": fragment})
            emitted.append({"type": "assistant_response", "id": self._id(key), "text": text})
            self.completed.add(key)
            self.active.pop(key, None)
        return emitted


_responses = ResponseAssembler()


def _inspect_values(value, path="", depth=0):
    """Return exact marker paths and nested command types, without text values."""
    if depth > 20:
        return [], []
    matches = []
    types = []
    if isinstance(value, dict):
        for key, child in value.items():
            field = _safe_field(key)
            child_path = "{}.{}".format(path, field) if path else field
            if (field in ("type", "command_type", "kind", "op") and isinstance(child, str)
                    and re.fullmatch(r"[A-Za-z_][A-Za-z0-9_.-]{0,63}", child)):
                types.append({"path": child_path, "value": child})
            found, nested_types = _inspect_values(child, child_path, depth + 1)
            matches.extend(found)
            types.extend(nested_types)
    elif isinstance(value, list):
        for index, child in enumerate(value):
            found, nested_types = _inspect_values(child, "{}[{}]".format(path, index), depth + 1)
            matches.extend(found)
            types.extend(nested_types)
    elif isinstance(value, str) and _marker and _marker in value:
        matches.append(path)
    return matches, types


def _executable_path(pid):
    libproc = ctypes.CDLL("/usr/lib/libproc.dylib")
    libproc.proc_pidpath.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32]
    libproc.proc_pidpath.restype = ctypes.c_int
    path = ctypes.create_string_buffer(4096)
    count = libproc.proc_pidpath(pid, path, len(path))
    if count <= 0:
        raise RuntimeError("cannot locate process executable")
    return Path(path.value.decode()).resolve()


def _sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as file:
        for block in iter(lambda: file.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def _verify_process(pid):
    executable = _executable_path(pid)
    if executable.name != "Skydive" or executable.parent.name != "MacOS":
        raise RuntimeError("PID is not the Skydive executable")
    contents = executable.parent.parent
    if contents.name != "Contents" or contents.parent.name != "Skydive.app":
        raise RuntimeError("PID is not inside Skydive.app")
    framework = contents / "Frameworks/LiveKitWebRTC.framework/LiveKitWebRTC"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    if info.get("CFBundleVersion") != APP_VERSION or info.get("SkydiveCommitSHA") != APP_COMMIT:
        raise RuntimeError("unsupported Skydive build")
    if _sha256(executable) != APP_SHA256 or _sha256(framework) != WEBRTC_SHA256:
        raise RuntimeError("Skydive or LiveKitWebRTC hash differs from the inspected build")
    return executable


def _discover_pid():
    result = subprocess.run(["pgrep", "-x", "Skydive"], capture_output=True, text=True)
    matches = []
    for line in result.stdout.splitlines():
        pid = int(line)
        try:
            _verify_process(pid)
        except (OSError, RuntimeError, ValueError):
            continue
        matches.append(pid)
    if len(matches) != 1:
        raise RuntimeError("expected one running inspected Skydive process; pass --pid")
    return matches[0]


def _read(process, address, size):
    error = _lldb.SBError()
    data = process.ReadMemory(address, size, error)
    if not error.Success() or len(data) != size:
        raise ValueError("unreadable event memory")
    return data


def _u64(process, address):
    return struct.unpack("<Q", _read(process, address, 8))[0]


def _event_bytes(process, buffer_object):
    # LKRTCDataBuffer has a webrtc::CopyOnWriteBuffer pointer at +8. Its data
    # getter in the pinned framework reads shared+16, offset+8, size+16.
    cow = _u64(process, buffer_object + 8)
    if not cow:
        return None
    shared = _u64(process, cow)
    offset = _u64(process, cow + 8)
    size = _u64(process, cow + 16)
    if not shared or not 0 < size <= MAX_EVENT_BYTES or offset > MAX_EVENT_BYTES:
        return None
    data_start = _u64(process, shared + 16)
    if not data_start:
        return None
    return _read(process, data_start + offset, size)


def _handle_event(frame):
    """Copy and filter one event while the target is at the breakpoint."""
    global _stop, _reported_commands
    try:
        address = frame.FindRegister("x3").GetValueAsUnsigned()
        payload = _event_bytes(frame.GetThread().GetProcess(), address)
        if payload is None:
            return
        event = json.loads(payload)
        if not isinstance(event, dict):
            return
        kind = event.get("type")
        if _diagnose and kind not in _seen_types:
            _seen_types.add(kind)
            print("event type: {}".format(kind), file=sys.stderr, flush=True)
        if kind == "session.created":
            _id_tokens.clear()
            _command_history.clear()
        if kind == "computer.commands" and _marker:
            updates = event.get("updates")
            for update in updates if isinstance(updates, list) else []:
                summary = _command_summary(update)
                if summary is not None:
                    _command_history.append(summary)
        if _marker or _diagnose_schema:
            matches, types = _inspect_values(event)
            if matches:
                print("marker paths in {}: {}".format(kind, json.dumps(matches)),
                      file=sys.stderr, flush=True)
                if kind == "computer.commands":
                    updates = event.get("updates")
                    for index, update in enumerate(updates if isinstance(updates, list) else []):
                        if not any(path.startswith("updates[{}].".format(index)) for path in matches):
                            continue
                        if not isinstance(update, dict):
                            continue
                        command = update.get("command")
                        command = command if isinstance(command, dict) else {}
                        metadata = {
                            "index": index,
                            "op": _safe_enum(update.get("op")),
                            "command_type": _safe_enum(command.get("type")),
                            "tool": _safe_enum(command.get("tool")),
                            "has_update_id": "id" in update,
                            "has_command_id": "command_id" in update or "command_id" in command,
                        }
                        print("marker command metadata: {}".format(json.dumps(metadata)),
                              file=sys.stderr, flush=True)
                        matched_id = _command_summary(update)["id_token"]
                        if matched_id is not None:
                            history = [entry for entry in _command_history
                                       if entry["id_token"] == matched_id]
                            print("marker command sequence: {}".format(json.dumps(history)),
                                  file=sys.stderr, flush=True)
            if _diagnose_schema and kind == "computer.commands" and not _reported_commands:
                _reported_commands = True
                updates = event.get("updates")
                updates = updates if isinstance(updates, list) else []
                update_keys = sorted({_safe_field(key) for update in updates if isinstance(update, dict)
                                      for key in update.keys()})
                command_keys = set()
                for update in updates:
                    if isinstance(update, dict) and isinstance(update.get("command"), dict):
                        command_keys.update(_safe_field(key) for key in update["command"].keys())
                print("computer.commands keys: {}".format(
                    json.dumps([_safe_field(key) for key in event.keys()])),
                    file=sys.stderr, flush=True)
                print("computer.commands update keys: {} command keys: {}".format(
                    json.dumps(update_keys), json.dumps(sorted(command_keys))), file=sys.stderr, flush=True)
                print("computer.commands nested types: {}".format(json.dumps(types)),
                      file=sys.stderr, flush=True)
        for response in _responses.feed(event):
            _emit(response)
    except Exception as error:
        # Never leave a receive-thread breakpoint stopped for a malformed or
        # unrelated packet, and never print raw event bytes or text.
        kind = type(error).__name__
        if _diagnose and kind not in _seen_errors:
            _seen_errors.add(kind)
            print("ignored event error: {}".format(kind), file=sys.stderr, flush=True)


def _signal_stop(signum, frame):
    global _stop
    _stop = True


def _uuid(module):
    return module.GetUUIDString().replace("-", "").upper()


def _loaded_module(target, name, uuid):
    matches = []
    for index in range(target.GetNumModules()):
        module = target.GetModuleAtIndex(index)
        if module.GetFileSpec().GetFilename() == name and _uuid(module) == uuid:
            matches.append(module)
    if len(matches) != 1:
        raise RuntimeError("expected one loaded {} image with pinned UUID".format(name))
    return matches[0]


def _load_lldb():
    global _lldb
    developer = Path(subprocess.check_output(["xcode-select", "-p"], text=True).strip())
    python_path = developer.parent / "SharedFrameworks/LLDB.framework/Resources/Python"
    if not python_path.is_dir():
        raise RuntimeError("full Xcode LLDB Python package is required")
    sys.path.insert(0, str(python_path))
    import lldb
    _lldb = lldb


def _run(pid, executable, test_symbol=None):
    global _lost_final
    _load_lldb()
    _lldb.SBDebugger.Initialize()
    debugger = _lldb.SBDebugger.Create()
    debugger.SetAsync(False)
    process = None
    try:
        target = debugger.CreateTarget(str(executable))
        if not target.IsValid():
            raise RuntimeError("LLDB could not create the Skydive target")
        error = _lldb.SBError()
        process = target.AttachToProcessWithID(debugger.GetListener(), pid, error)
        if not error.Success() or not process.IsValid():
            raise RuntimeError("LLDB attach failed: {}".format(error.GetCString()))
        if test_symbol is not None:
            signals = process.GetUnixSignals()
            signals.SetShouldStop(signal.SIGUSR1, False)
            signals.SetShouldNotify(signal.SIGUSR1, False)
        if test_symbol is None:
            app = _loaded_module(target, "Skydive", APP_UUID)
            _loaded_module(target, "LiveKitWebRTC", WEBRTC_UUID)
            header = app.GetObjectFileHeaderAddress().GetLoadAddress(target)
            if header == _lldb.LLDB_INVALID_ADDRESS:
                raise RuntimeError("cannot resolve Skydive image address")
            breakpoint = target.BreakpointCreateByAddress(header + CALLBACK_OFFSET)
        else:
            breakpoint = target.BreakpointCreateByName(test_symbol, executable.name)
        if not breakpoint.IsValid() or breakpoint.GetNumLocations() != 1:
            raise RuntimeError("receive breakpoint did not resolve")
        listener = debugger.GetListener()
        writer = threading.Thread(target=_write_output, name="skydivemon-output", daemon=True)
        writer.start()
        stale = _lldb.SBEvent()
        while listener.GetNextEvent(stale):
            stale = _lldb.SBEvent()
        print("listening to Skydive PID {}".format(pid), file=sys.stderr, flush=True)
        debugger.SetAsync(True)
        resume_error = process.Continue()
        if not resume_error.Success():
            raise RuntimeError("LLDB resume failed: {}".format(resume_error.GetCString()))
        while not _stop:
            event = _lldb.SBEvent()
            if not listener.WaitForEvent(1, event):
                continue
            if not _lldb.SBProcess.EventIsProcessEvent(event):
                continue
            event_state = _lldb.SBProcess.GetStateFromEvent(event)
            state = process.GetState()
            if state in (_lldb.eStateExited, _lldb.eStateDetached):
                break
            if state == _lldb.eStateCrashed:
                raise RuntimeError("Skydive crashed; detaching")
            if event_state == _lldb.eStateStopped and state == _lldb.eStateStopped:
                hit = None
                for i in range(process.GetNumThreads()):
                    thread = process.GetThreadAtIndex(i)
                    reason = thread.GetStopReason()
                    if reason in (_lldb.eStopReasonSignal, _lldb.eStopReasonException):
                        raise RuntimeError("Skydive stopped on a signal or exception; detaching")
                    if (reason == _lldb.eStopReasonBreakpoint
                            and thread.GetStopReasonDataCount() >= 1
                            and thread.GetStopReasonDataAtIndex(0) == breakpoint.GetID()):
                        hit = thread
                if hit is not None:
                    _handle_event(hit.GetFrameAtIndex(0))
                resume_error = process.Continue()
                if not resume_error.Success() and process.GetState() != _lldb.eStateRunning:
                    raise RuntimeError("LLDB could not resume Skydive")
    finally:
        if process is not None and process.IsValid():
            state = process.GetState()
            if state not in (_lldb.eStateExited, _lldb.eStateDetached):
                detach_error = process.Detach()
                if not detach_error.Success():
                    print("skydivemon: LLDB detach failed", file=sys.stderr, flush=True)
        if 'writer' in locals():
            _emit(None)
            writer.join(timeout=1)
            if writer.is_alive():
                _lost_final += 1
        if _dropped_output:
            print("skydivemon: dropped {} output events".format(_dropped_output),
                  file=sys.stderr, flush=True)
        if _lost_final:
            print("skydivemon: lost {} finalized responses; output stalled".format(_lost_final),
                  file=sys.stderr, flush=True)
        if _output_broken:
            print("skydivemon: output pipe closed; response delivery interrupted",
                  file=sys.stderr, flush=True)
        _lldb.SBDebugger.Destroy(debugger)
        _lldb.SBDebugger.Terminate()


def main():
    global _diagnose, _diagnose_schema, _marker
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pid", type=int, help="Skydive PID (otherwise auto-discovered)")
    parser.add_argument("--diagnose", action="store_true", help="print distinct event types to stderr")
    parser.add_argument("--diagnose-schema", action="store_true",
                        help="print computer.commands field names and command types once")
    parser.add_argument("--marker", help="report paths containing this exact test phrase, never values")
    parser.add_argument("--unsafe-live", action="store_true",
                        help="allow experimental debugger attachment")
    args = parser.parse_args()
    if not args.unsafe_live:
        print("skydivemon: live attachment requires --unsafe-live", file=sys.stderr)
        return 2
    _diagnose = args.diagnose
    _diagnose_schema = args.diagnose_schema
    _marker = args.marker
    for signum in (signal.SIGINT, signal.SIGTERM):
        signal.signal(signum, _signal_stop)
    try:
        pid = args.pid or _discover_pid()
        executable = _verify_process(pid)
        _run(pid, executable)
        if _lost_final or _output_broken:
            return 1
    except (OSError, RuntimeError, subprocess.CalledProcessError) as error:
        print("skydivemon: {}".format(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
