#!/usr/bin/python3
"""Read Skydive's text1 response commands with a pinned LLDB breakpoint.

Stdout contains request_started, assistant_delta, and assistant_response JSON
lines. Diagnostics go to stderr. The app bundle and on-disk data are never
modified.
"""

import argparse
from collections import deque
import ctypes
import hashlib
import json
import os
import queue
import plistlib
import re
import select
import signal
import struct
import subprocess
import sys
import threading
import time
import uuid
from pathlib import Path


APP_SHA256 = "1d88c39b3933e46e785f795099e91bcd0ac0dd39a18489d3a60d681844266493"
WEBRTC_SHA256 = "3e8fa445b99e471aee1fba93605010a960dd4dc63a07ca0ea54e499d725dd17b"
APP_UUID = "3B000574FA693903917C3B52D1965A80"
WEBRTC_UUID = "15DB18B42AF6A7E995C76F75FABD257A"
APP_VERSION = "1002552"
APP_COMMIT = "9e02b9abfd07fe04508ab8e1376fb203496cfede"
CALLBACK_OFFSET = 0xBD1278  # TransceiverPeer dataChannel:didReceiveMessageWithBuffer:
MAX_EVENT_BYTES = 256 * 1024
RAW_QUEUE_LIMIT = 64
PAUSE_HISTOGRAM_LIMIT_MS = 2000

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
_raw_events = queue.Queue(maxsize=RAW_QUEUE_LIMIT)
_raw_lost = 0
_raw_worker_broken = False
_pause_count = 0
_pause_max_ns = 0
_pause_histogram = [0] * (PAUSE_HISTOGRAM_LIMIT_MS + 2)
_command_history = deque(maxlen=512)
_id_tokens = {}
TRACE_LIMIT = 512
TRACE_REQUEST_LIMIT = 64
TRACE_REQUEST_MAX_CHARS = 4096
TRACE_EVENT_TYPES = frozenset(("session.created", "session.closed", "input.accepted",
                               "memory.update", "annotations.clear"))
_trace_updates = False
_trace_count = 0
_trace_truncated = False
_trace_dropped = 0
_trace_broken = False
_trace_output = queue.Queue(maxsize=TRACE_LIMIT + 1)
_trace_fragments = {}
_trace_requests = {}


def _emit(event):
    """Queue decoded output without waiting for the stdout writer."""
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


def _write_trace():
    global _stop, _trace_broken
    while True:
        line = _trace_output.get()
        if line is None:
            return
        try:
            print(line, file=sys.stderr, flush=True)
        except Exception:
            _trace_broken = True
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
            _trace_fragments.clear()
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


def _trace_summary(update, session, id_token, observed_ns, prior_fragments):
    """Describe a command update without retaining its ID or text values."""
    command = update.get("command")
    command = command if isinstance(command, dict) else {}
    preview = update.get("inkPreview")
    preview = preview if isinstance(preview, dict) else {}
    append = update.get("append")
    text = command.get("text")
    ready = update.get("op") == "ready" and isinstance(text, str)
    joined_prior = "".join(prior_fragments) if ready and prior_fragments else None
    last_append = prior_fragments[-1] if joined_prior is not None else None
    after_colon = joined_prior.split(":", 1)[1] if joined_prior is not None and ":" in joined_prior else None
    return {
        "session": session,
        "id_token": id_token,
        "monotonic_ns": observed_ns,
        "op": _safe_enum(update.get("op")),
        "command_type": _safe_enum(update.get("command_type")) or _safe_enum(command.get("type")),
        "ink_preview_tool": _safe_enum(preview.get("tool")),
        "ready_tool": _safe_enum(command.get("tool")) if update.get("op") == "ready" else None,
        "append_chars": len(append) if isinstance(append, str) else None,
        "append_bytes": len(append.encode("utf-8")) if isinstance(append, str) else None,
        "ready_text_chars": len(text) if ready else None,
        "ready_text_bytes": len(text.encode("utf-8")) if ready else None,
        "prior_append_count": len(prior_fragments) if ready else None,
        "prior_append_chars": len(joined_prior) if joined_prior is not None else None,
        "prior_append_prefix_of_ready": text.startswith(joined_prior) if joined_prior is not None else None,
        "prior_append_equals_ready": text == joined_prior if joined_prior is not None else None,
        "last_append_prefix_of_ready": text.startswith(last_append) if last_append is not None else None,
        "prior_has_colon": after_colon is not None if joined_prior is not None else None,
        "prior_after_colon_chars": len(after_colon) if after_colon is not None else None,
        "prior_after_colon_prefix_of_ready": text.startswith(after_colon) if after_colon is not None else None,
    }


def _trace_record_kinds(records):
    """Count only known item kinds; never copy an event value into the trace."""
    kinds = {"user_text": 0, "assistant_text": 0, "other": 0, "missing": 0}
    for record in records:
        kind = record.get("kind") if isinstance(record, dict) else None
        if kind in ("user_text", "assistant_text"):
            kinds[kind] += 1
        elif kind is None:
            kinds["missing"] += 1
        else:
            kinds["other"] += 1
    return {kind: count for kind, count in kinds.items() if count}


def _trace_request(value, field, source=None):
    """Give one nonempty prompt an opaque token within the current session."""
    if not isinstance(value, str) or not value.strip():
        return None
    metadata = {"field": field, "chars": len(value)}
    if field == "task.request":
        metadata["source"] = (source if source in ("typed", "spoken_summary") else
                              "missing" if source is None else "other")
    token = _trace_requests.get(value)
    if token is not None:
        metadata.update({"token": token, "status": "seen"})
    elif len(_trace_requests) >= TRACE_REQUEST_LIMIT or len(value) > TRACE_REQUEST_MAX_CHARS:
        metadata.update({"token": None, "status": "overflow"})
    else:
        token = len(_trace_requests) + 1
        _trace_requests[value] = token
        metadata.update({"token": token, "status": "new"})
    return metadata


def _queue_event_trace(event):
    """Place request boundaries in the command trace without text or raw IDs."""
    global _trace_count, _trace_truncated, _trace_dropped, _stop
    kind = event.get("type") if isinstance(event, dict) else None
    if not isinstance(kind, str) or kind not in TRACE_EVENT_TYPES:
        return
    if kind == "session.created":
        _trace_requests.clear()
    if _trace_count >= TRACE_LIMIT:
        _trace_truncated = True
        return
    summary = {
        "session": _responses.session + (kind == "session.created"),
        "monotonic_ns": time.monotonic_ns(),
        "event_type": kind,
        "has_submission_id": "submission_id" in event if kind == "input.accepted" else None,
    }
    if kind == "memory.update":
        update = event.get("update")
        update = update if isinstance(update, dict) else {}
        items = update.get("upsert_items")
        tasks = update.get("upsert_tasks")
        items = items if isinstance(items, list) else []
        tasks = tasks if isinstance(tasks, list) else []
        requests = []
        unreported_requests = 0
        for field, records in (("task.request", tasks), ("item.user_text", items)):
            for record in records:
                if not isinstance(record, dict):
                    continue
                if field == "item.user_text" and record.get("kind") != "user_text":
                    continue
                value = record.get("request" if field == "task.request" else "text")
                if len(requests) >= TRACE_REQUEST_LIMIT:
                    if isinstance(value, str) and value.strip():
                        unreported_requests += 1
                    continue
                metadata = _trace_request(value, field, record.get("source"))
                if metadata is not None:
                    requests.append(metadata)
        summary.update({
            "upsert_items": len(items),
            "upsert_item_kinds": _trace_record_kinds(items),
            "upsert_tasks": len(tasks),
            "upsert_task_kinds": _trace_record_kinds(tasks),
            "tasks_with_request": sum(isinstance(task, dict) and "request" in task
                                      for task in tasks),
            "requests": requests,
            "unreported_requests": unreported_requests,
        })
    try:
        _trace_output.put_nowait("event trace: " + json.dumps(summary, separators=(",", ":")))
        _trace_count += 1
    except (UnicodeError, ValueError, TypeError):
        _trace_dropped += 1
    except queue.Full:
        _trace_dropped += 1
        _stop = True


def _queue_trace(update):
    global _trace_count, _trace_truncated, _trace_dropped, _stop
    if not isinstance(update, dict):
        return
    if _trace_count >= TRACE_LIMIT:
        _trace_truncated = True
        return
    token = _id_token(update.get("command_id"))
    if token is None:
        return
    try:
        command_id = update["command_id"]
        key = (type(command_id).__name__, command_id)
        op = update.get("op")
        if op == "begin":
            _trace_fragments[key] = []
        prior_fragments = _trace_fragments.get(key, [])
        summary = _trace_summary(update, _responses.session, token,
                                 time.monotonic_ns(), prior_fragments)
        line = "update trace: " + json.dumps(summary, separators=(",", ":"))
        _trace_output.put_nowait(line)
        _trace_count += 1
        if op == "delta" and isinstance(update.get("append"), str):
            _trace_fragments.setdefault(key, []).append(update["append"])
        if op in ("ready", "cancelled"):
            _trace_fragments.pop(key, None)
    except (UnicodeError, ValueError, TypeError):
        _trace_dropped += 1
    except queue.Full:
        _trace_dropped += 1
        _stop = True


class ResponseAssembler:
    """Emit request boundaries and confirmed text1 ink commands."""

    def __init__(self, run_id=None):
        self.run_id = uuid.uuid4().hex if run_id is None else run_id
        self.session = 0
        self.next_id = 0
        self.next_request_id = 0
        self.ids = {}
        self.active = {}
        self.completed = set()
        self.seen_tasks = set()

    def _id(self, command_id):
        if command_id not in self.ids:
            self.next_id += 1
            self.ids[command_id] = "{}-s{}-c{}".format(
                self.run_id, self.session, self.next_id)
        return self.ids[command_id]

    def feed(self, event):
        kind = event.get("type")
        if kind == "session.created":
            self.session += 1
            self.next_id = 0
            self.next_request_id = 0
            self.ids.clear()
            self.active.clear()
            self.completed.clear()
            self.seen_tasks.clear()
            return []
        if kind == "session.closed":
            self.active.clear()
            return []
        if kind == "memory.update":
            update = event.get("update")
            tasks = update.get("upsert_tasks") if isinstance(update, dict) else None
            if not isinstance(tasks, list):
                return []
            emitted = []
            for task in tasks:
                if not isinstance(task, dict):
                    continue
                task_id = task.get("id")
                if (not isinstance(task_id, (str, int)) or isinstance(task_id, bool)
                        or task_id == ""):
                    continue
                source = task.get("source")
                request = task.get("request")
                if source not in ("typed", "spoken_summary") or not isinstance(request, str) or not request.strip():
                    continue
                key = (type(task_id).__name__, task_id)
                if key in self.seen_tasks:
                    continue
                # A command already drawing belongs to the prior request. Its
                # later ready update must not restart speech after this boundary.
                self.completed.update(self.active)
                self.active.clear()
                self.seen_tasks.add(key)
                self.next_request_id += 1
                emitted.append({"type": "request_started",
                                "id": "{}-s{}-q{}".format(self.run_id, self.session,
                                                          self.next_request_id),
                                "source": source})
            return emitted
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


def _capture_event_bytes(frame):
    """Copy only the bounded message bytes while the target is stopped."""
    address = frame.FindRegister("x3").GetValueAsUnsigned()
    return _event_bytes(frame.GetThread().GetProcess(), address)


def _process_event_bytes(payload):
    """Decode and emit one copied message after the target has resumed."""
    global _stop, _reported_commands
    try:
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
            _trace_fragments.clear()
        if _trace_updates:
            _queue_event_trace(event)
        if kind == "computer.commands" and _marker:
            updates = event.get("updates")
            for update in updates if isinstance(updates, list) else []:
                summary = _command_summary(update)
                if summary is not None:
                    _command_history.append(summary)
        if kind == "computer.commands" and _trace_updates:
            updates = event.get("updates")
            for update in updates if isinstance(updates, list) else []:
                _queue_trace(update)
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
        # A malformed or unrelated packet must not stop later messages.
        # Never print raw event bytes or text.
        kind = type(error).__name__
        if _diagnose and kind not in _seen_errors:
            _seen_errors.add(kind)
            print("ignored event error: {}".format(kind), file=sys.stderr, flush=True)


def _process_raw_events():
    """Preserve receive order while parsing and diagnostics run off the stop path."""
    global _stop, _raw_worker_broken, _raw_lost
    while True:
        packet = _raw_events.get()
        if packet is None:
            return
        try:
            payload, error_kind = packet
            if error_kind is not None:
                if _diagnose and error_kind not in _seen_errors:
                    _seen_errors.add(error_kind)
                    print("ignored event error: {}".format(error_kind),
                          file=sys.stderr, flush=True)
            else:
                _process_event_bytes(payload)
        except Exception:
            _raw_worker_broken = True
            _raw_lost += 1
            _stop = True
            return


def _record_pause(start_ns):
    """Keep bounded millisecond buckets and an exact maximum for stop latency."""
    global _pause_count, _pause_max_ns
    elapsed_ns = time.monotonic_ns() - start_ns
    _pause_count += 1
    _pause_max_ns = max(_pause_max_ns, elapsed_ns)
    bucket = min((elapsed_ns + 999_999) // 1_000_000,
                 PAUSE_HISTOGRAM_LIMIT_MS + 1)
    _pause_histogram[bucket] += 1


def _report_pauses():
    if not _pause_count:
        return
    threshold = (_pause_count * 95 + 99) // 100
    seen = 0
    for bucket, count in enumerate(_pause_histogram):
        seen += count
        if seen >= threshold:
            bound_ms = (bucket if bucket <= PAUSE_HISTOGRAM_LIMIT_MS
                        else _pause_max_ns / 1_000_000)
            break
    print("inkfall: breakpoint handling to resume count={} max_ms={:.3f} p95_upper_ms={:.3f}".format(
        _pause_count, _pause_max_ns / 1_000_000, bound_ms),
        file=sys.stderr, flush=True)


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


def _start_watchdog(pid):
    script = Path(__file__).with_name("watchdog.py")
    if not script.is_file():
        raise RuntimeError("independent stall watchdog is missing")
    read_fd, write_fd = os.pipe()
    watchdog = None
    try:
        watchdog = subprocess.Popen(
            [sys.executable, str(script), "--tap-pid", str(os.getpid()),
             "--target-pid", str(pid), "--stall-seconds", "5",
             "--ready-fd", str(write_fd)],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL, start_new_session=True,
            pass_fds=(write_fd,))
        os.close(write_fd)
        write_fd = None
        readable, _, _ = select.select([read_fd], [], [], 2)
        if not readable or os.read(read_fd, 1) != b"R":
            raise RuntimeError("independent stall watchdog did not arm")
        return watchdog
    except Exception:
        if watchdog is not None:
            _stop_watchdog(watchdog)
        raise
    finally:
        os.close(read_fd)
        if write_fd is not None:
            os.close(write_fd)


def _stop_watchdog(watchdog):
    if watchdog.poll() is None:
        watchdog.terminate()
    try:
        watchdog.wait(timeout=2)
    except subprocess.TimeoutExpired:
        watchdog.kill()
        watchdog.wait(timeout=2)


def _run(pid, executable, test_symbol=None, watchdog=None):
    global _lost_final, _trace_dropped, _raw_lost, _raw_worker_broken, _stop
    _load_lldb()
    _lldb.SBDebugger.Initialize()
    debugger = _lldb.SBDebugger.Create()
    debugger.SetAsync(False)
    process = None
    attach_setup_ms = None
    try:
        target = debugger.CreateTarget(str(executable))
        if not target.IsValid():
            raise RuntimeError("LLDB could not create the Skydive target")
        error = _lldb.SBError()
        process = target.AttachToProcessWithID(debugger.GetListener(), pid, error)
        if not error.Success() or not process.IsValid():
            raise RuntimeError("LLDB attach failed: {}".format(error.GetCString()))
        attached_ns = time.monotonic_ns()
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
        writer = threading.Thread(target=_write_output, name="inkfall-output", daemon=True)
        writer.start()
        trace_writer = threading.Thread(target=_write_trace, name="inkfall-stderr", daemon=True)
        trace_writer.start()
        raw_worker = threading.Thread(target=_process_raw_events, name="inkfall-capture", daemon=True)
        raw_worker.start()
        stale = _lldb.SBEvent()
        while listener.GetNextEvent(stale):
            stale = _lldb.SBEvent()
        debugger.SetAsync(True)
        resume_error = process.Continue()
        if not resume_error.Success():
            raise RuntimeError("LLDB resume failed: {}".format(resume_error.GetCString()))
        attach_setup_ms = (time.monotonic_ns() - attached_ns) / 1_000_000
        _trace_output.put_nowait("listening to Skydive PID {}".format(pid))
        while not _stop:
            if watchdog is not None and watchdog.poll() is not None:
                if process.GetState() in (_lldb.eStateExited, _lldb.eStateDetached):
                    break
                raise RuntimeError("independent stall watchdog exited during capture")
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
                pause_start = time.monotonic_ns()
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
                payload = None
                capture_error = None
                if hit is not None:
                    try:
                        payload = _capture_event_bytes(hit.GetFrameAtIndex(0))
                    except Exception as error:
                        capture_error = type(error).__name__
                resume_error = process.Continue()
                if not resume_error.Success() and process.GetState() != _lldb.eStateRunning:
                    raise RuntimeError("LLDB could not resume Skydive")
                _record_pause(pause_start)
                if payload is not None or capture_error is not None:
                    try:
                        _raw_events.put_nowait((payload, capture_error))
                    except queue.Full:
                        _raw_lost += 1
                        _stop = True
    finally:
        if process is not None and process.IsValid():
            state = process.GetState()
            if state not in (_lldb.eStateExited, _lldb.eStateDetached):
                detach_error = process.Detach()
                if not detach_error.Success():
                    print("inkfall: LLDB detach failed", file=sys.stderr, flush=True)
        if 'raw_worker' in locals():
            if raw_worker.is_alive():
                try:
                    _raw_events.put(None, timeout=2)
                except queue.Full:
                    _raw_worker_broken = True
                raw_worker.join(timeout=2)
            if raw_worker.is_alive():
                _raw_worker_broken = True
            if _raw_worker_broken:
                _raw_lost += _raw_events.qsize()
        if 'writer' in locals():
            _emit(None)
            writer.join(timeout=1)
            if writer.is_alive():
                _lost_final += 1
        if 'trace_writer' in locals():
            try:
                _trace_output.put_nowait(None)
            except queue.Full:
                _trace_dropped += 1
            trace_writer.join(timeout=1)
            if trace_writer.is_alive():
                _trace_dropped += 1
        if _dropped_output:
            print("inkfall: dropped {} output events".format(_dropped_output),
                  file=sys.stderr, flush=True)
        if _lost_final:
            print("inkfall: lost {} finalized responses; output stalled".format(_lost_final),
                  file=sys.stderr, flush=True)
        if _output_broken:
            print("inkfall: output pipe closed; response delivery interrupted",
                  file=sys.stderr, flush=True)
        if _trace_truncated:
            print("inkfall: trace reached its {}-entry limit".format(TRACE_LIMIT),
                  file=sys.stderr, flush=True)
        if _trace_dropped or _trace_broken:
            print("inkfall: trace lost {} entries".format(_trace_dropped),
                  file=sys.stderr, flush=True)
        if _raw_lost:
            print("inkfall: lost {} captured events".format(_raw_lost),
                  file=sys.stderr, flush=True)
        if _raw_worker_broken:
            print("inkfall: capture worker failed to drain", file=sys.stderr, flush=True)
        if attach_setup_ms is not None:
            print("inkfall: attach to initial resume lower_bound_ms={:.3f}".format(
                attach_setup_ms), file=sys.stderr, flush=True)
        _report_pauses()
        _lldb.SBDebugger.Destroy(debugger)
        _lldb.SBDebugger.Terminate()
    if _raw_lost or _raw_worker_broken:
        raise RuntimeError("capture queue overflowed or failed to drain")


def main():
    global _diagnose, _diagnose_schema, _marker, _trace_updates
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pid", type=int, help="Skydive PID (otherwise auto-discovered)")
    parser.add_argument("--diagnose", action="store_true", help="print distinct event types to stderr")
    parser.add_argument("--diagnose-schema", action="store_true",
                        help="print computer.commands field names and command types once")
    parser.add_argument("--marker", help="report paths containing this exact test phrase, never values")
    parser.add_argument("--trace-updates", action="store_true",
                        help="trace up to 512 command updates and request boundaries as metadata only")
    parser.add_argument("--unsafe-live", action="store_true",
                        help="allow experimental debugger attachment")
    args = parser.parse_args()
    if not args.unsafe_live:
        print("inkfall: live attachment requires --unsafe-live", file=sys.stderr)
        return 2
    _diagnose = args.diagnose
    _diagnose_schema = args.diagnose_schema
    _marker = args.marker
    _trace_updates = args.trace_updates
    for signum in (signal.SIGINT, signal.SIGTERM):
        signal.signal(signum, _signal_stop)
    try:
        pid = args.pid or _discover_pid()
        executable = _verify_process(pid)
        watchdog = _start_watchdog(pid)
        try:
            _run(pid, executable, watchdog=watchdog)
        finally:
            _stop_watchdog(watchdog)
        if (_lost_final or _output_broken or _trace_dropped or _trace_broken
                or _trace_truncated or _raw_lost or _raw_worker_broken):
            return 1
    except (OSError, RuntimeError, subprocess.CalledProcessError) as error:
        print("inkfall: {}".format(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
