#!/usr/bin/python3
"""Speak Skydive assistant JSONL with the local macOS voice."""

import argparse
from collections import deque
import json
import os
import selectors
import stat
import subprocess
import sys
import threading


class SpeechQueue:
    """Keep stdin draining while say speaks; prioritize finalized replies."""

    def __init__(self, limit=128):
        self.items = deque()
        self.limit = limit
        self.condition = threading.Condition()
        self.closed = False
        self.generation = 0
        self.active = None
        self.dropped_chunks = 0
        self.dropped_final = 0

    def put(self, text, final):
        if not text.strip():
            return True
        with self.condition:
            if not final and len(self.items) >= max(1, self.limit // 2):
                self.dropped_chunks += 1
                return False
            if len(self.items) >= self.limit:
                self.dropped_final += 1
                return False
            self.items.append((text, final))
            self.condition.notify()
            return True

    def get(self):
        with self.condition:
            while not self.items and not self.closed:
                self.condition.wait()
            if self.items:
                return (*self.items.popleft(), self.generation)
            return None

    def is_current(self, generation):
        with self.condition:
            return generation == self.generation

    def register(self, generation, process):
        with self.condition:
            if generation != self.generation:
                return False
            self.active = process
            return True

    def release(self, process):
        with self.condition:
            if self.active is process:
                self.active = None

    def interrupt(self):
        with self.condition:
            self.generation += 1
            self.items.clear()
            process = self.active
            self.active = None
        if process is not None:
            _stop_process(process)

    def close(self):
        with self.condition:
            self.closed = True
            self.condition.notify_all()


def _stop_process(process):
    if process.poll() is not None:
        return
    try:
        process.terminate()
    except ProcessLookupError:
        return
    try:
        process.wait(timeout=0.5)
    except subprocess.TimeoutExpired:
        try:
            process.kill()
        except ProcessLookupError:
            return
        try:
            process.wait(timeout=0.5)
        except subprocess.TimeoutExpired:
            pass


def _sentence_end(text, start):
    for index in range(start, len(text)):
        if text[index] in ".!?" and (index + 1 == len(text) or text[index + 1].isspace()):
            return index + 1
    return None


class SpeechInput:
    def __init__(self, mode, speech_queue, *, barge_in=True):
        self.mode = mode
        self.queue = speech_queue
        self.barge_in = barge_in
        self.states = {}
        self.completed = set()

    def feed(self, event):
        if not isinstance(event, dict):
            return
        kind = event.get("type")
        if kind == "request_started":
            if (self.barge_in and isinstance(event.get("id"), str) and event["id"]
                    and event.get("source") in ("typed", "spoken_summary")):
                self.completed.update(self.states)
                self.states.clear()
                self.queue.interrupt()
            return
        response_id = event.get("id")
        text = event.get("text")
        if kind not in ("assistant_delta", "assistant_response"):
            return
        if not isinstance(response_id, (str, int)) or isinstance(response_id, bool):
            return
        if not isinstance(text, str) or not text:
            return
        if response_id in self.completed:
            return
        if kind == "assistant_delta":
            if self.mode != "stream":
                return
            state = self.states.setdefault(response_id, {"received": "", "queued": 0})
            state["received"] += text
            while True:
                end = _sentence_end(state["received"], state["queued"])
                if end is None:
                    break
                if self.queue.put(state["received"][state["queued"]:end].strip(), final=False):
                    state["queued"] = end
                else:
                    break
            return
        self.completed.add(response_id)
        if self.mode == "complete":
            self.queue.put(text, final=True)
            return
        state = self.states.pop(response_id, {"received": "", "queued": 0})
        queued_prefix = state["received"][:state["queued"]]
        if text.startswith(queued_prefix):
            self.queue.put(text[state["queued"]:].strip(), final=True)
        else:
            # A corrected final response supersedes the streamed prefix.
            self.queue.put(text, final=True)


def _speak_worker(speech_queue, voice, dry_run, result):
    command = ["/usr/bin/say"]
    if voice:
        command.extend(["-v", voice])
    command.extend(["-f", "-"])
    while True:
        item = speech_queue.get()
        if item is None:
            break
        text, _, generation = item
        if dry_run:
            if speech_queue.is_current(generation):
                result["utterances"] += 1
            continue
        if not speech_queue.is_current(generation):
            continue
        process = None
        try:
            # Do not feed text until registration checks the request generation.
            process = subprocess.Popen(command, stdin=subprocess.PIPE, text=True)
            if not speech_queue.register(generation, process):
                process.stdin.close()
                _stop_process(process)
                continue
            process.communicate(input=text, timeout=600)
            if process.returncode:
                raise subprocess.CalledProcessError(process.returncode, command)
        except subprocess.TimeoutExpired:
            if process is not None:
                _stop_process(process)
            if speech_queue.is_current(generation):
                result["error"] = 1
                break
        except (subprocess.CalledProcessError, OSError, UnicodeError) as error:
            if speech_queue.is_current(generation):
                result["error"] = getattr(error, "returncode", 1)
                break
        finally:
            if process is not None:
                speech_queue.release(process)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mode", choices=("complete", "stream"), default="complete")
    parser.add_argument("--voice", help="macOS voice name passed to say")
    parser.add_argument("--no-barge-in", dest="barge_in", action="store_false",
                        help="let current and queued speech finish when Skydive gets a new request")
    parser.add_argument("--dry-run", action="store_true", help="count utterances without speaking")
    args = parser.parse_args()
    speech_queue = SpeechQueue()
    consumer = SpeechInput(args.mode, speech_queue, barge_in=args.barge_in)
    result = {"utterances": 0, "error": None}
    worker = threading.Thread(target=_speak_worker,
                              args=(speech_queue, args.voice, args.dry_run, result), daemon=True)
    worker.start()
    regular_input = stat.S_ISREG(os.fstat(sys.stdin.fileno()).st_mode)
    selector = None
    if not regular_input:
        selector = selectors.DefaultSelector()
        selector.register(sys.stdin, selectors.EVENT_READ)
    pending = b""
    try:
        while result["error"] is None and not speech_queue.dropped_final:
            if selector is not None and not selector.select(0.25):
                continue
            chunk = os.read(sys.stdin.fileno(), 65536)
            if not chunk:
                break
            pending += chunk
            while b"\n" in pending:
                raw, pending = pending.split(b"\n", 1)
                try:
                    consumer.feed(json.loads(raw))
                except (json.JSONDecodeError, UnicodeDecodeError):
                    continue
            if speech_queue.dropped_final:
                break
        if pending and result["error"] is None and not speech_queue.dropped_final:
            try:
                consumer.feed(json.loads(pending))
            except (json.JSONDecodeError, UnicodeDecodeError):
                pass
    finally:
        if selector is not None:
            selector.close()
        speech_queue.close()
        worker.join()
    if speech_queue.dropped_chunks or speech_queue.dropped_final:
        print("speech queue dropped {} chunks and {} finalized segments".format(
            speech_queue.dropped_chunks, speech_queue.dropped_final), file=sys.stderr)
    if result["error"] is not None:
        print("speech failed with status {}".format(result["error"]), file=sys.stderr)
    if args.dry_run:
        count = result["utterances"]
        print(f"accepted {count} utterance{'s' if count != 1 else ''}", file=sys.stderr)
    return 1 if (speech_queue.dropped_chunks or speech_queue.dropped_final
                 or result["error"] is not None) else 0


if __name__ == "__main__":
    sys.exit(main())
