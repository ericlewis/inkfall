"""Validate incoming Skydive messages before diagnostics, state changes or speech."""

import json
import re
import time


class InvalidStream(RuntimeError):
    """Only fixed error descriptions may cross the diagnostic boundary."""


def _require(ok, description):
    if not ok:
        raise InvalidStream(description)


def _object(pairs):
    obj = dict(pairs)
    _require(len(obj) == len(pairs), "duplicate JSON fields")
    return obj


def _invalid_number(_value):
    raise InvalidStream("non-finite JSON number")


def _text(value):
    # JSON escapes can introduce lone surrogates even in a UTF-8 envelope.
    return isinstance(value, str) and bool(value.strip()) and bool(value.encode("utf-8"))


def _identifier(value):
    return type(value) is int or _text(value)


def _name(value):
    return isinstance(value, str) and re.fullmatch(r"[A-Za-z_][A-Za-z0-9_.-]{0,63}", value)


def _commands(event):
    updates = event.get("updates")
    _require(isinstance(updates, list), "missing command updates")
    recognized = False
    for update in updates:
        _require(isinstance(update, dict) and _identifier(update.get("command_id")),
                 "invalid command ID")
        op = update.get("op")
        _require(op in ("begin", "delta", "ready", "cancelled"), "unknown command operation")
        if "append" in update:
            _require(isinstance(update["append"], str), "invalid append")
            update["append"].encode("utf-8")
        if op == "begin":
            _require(_name(update.get("command_type")), "missing command type")
        if op != "ready":
            continue
        command = update.get("command")
        _require(isinstance(command, dict) and _name(command.get("type")), "invalid ready command")
        if command["type"] == "computer.ink":
            _require(_name(command.get("tool")), "missing ink tool")
            if command["tool"] == "text1":
                _require(_text(command.get("text")), "invalid text1 payload")
                recognized = True
    return recognized


def _memory(event):
    # Chunked transfers carry no task records for the response assembler.
    if "chunk" in event and "update" not in event:
        _require(isinstance(event["chunk"], dict), "invalid memory chunk")
        return False
    update = event.get("update")
    _require(isinstance(update, dict) and "chunk" not in event, "invalid memory update")
    tasks = update.get("upsert_tasks", [])
    _require(isinstance(tasks, list), "invalid task list")
    recognized = False
    for task in tasks:
        _require(isinstance(task, dict) and _identifier(task.get("id")), "invalid task ID")
        if task.get("source") in ("typed", "spoken_summary"):
            _require(_text(task.get("request")), "invalid task request")
            recognized = True
    return recognized


class EventValidator:
    """Bound initial observation and keep validating all later candidate batches."""

    def __init__(self):
        self.confirmed = False
        self.remaining = 256
        self.deadline = time.monotonic() + 120

    def check_deadline(self):
        _require(self.confirmed or time.monotonic() < self.deadline,
                 "no compatible events within 120 seconds")

    def decode(self, payload):
        self.check_deadline()
        try:
            event = json.loads(payload.decode("utf-8"), object_pairs_hook=_object,
                               parse_constant=_invalid_number)
            _require(isinstance(event, dict) and _name(event.get("type")), "invalid event envelope")
            kind = event["type"]
            if kind == "computer.commands":
                valid = _commands(event)
            elif kind == "memory.update":
                valid = _memory(event)
            else:
                valid = False
        except (ValueError, RecursionError) as error:
            raise InvalidStream("invalid UTF-8 or JSON") from error
        if valid:
            self.confirmed = True
        if not self.confirmed:
            self.remaining -= 1
            _require(self.remaining > 0, "no compatible events in 256 messages")
        return event
