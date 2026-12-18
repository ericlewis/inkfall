#!/usr/bin/python3
"""Standalone macOS smoke test. Attach only to our two-caller LiveKit fixture."""

import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path


CONTENTS = Path("/Applications/ChatGPT.app/Contents/Resources/Skydive.app/Contents")
APP = CONTENTS / "MacOS/Skydive"

PEER = r"""
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <errno.h>
#import <unistd.h>

@protocol RTCBuffer
- (instancetype)initWithData:(NSData *)data isBinary:(BOOL)binary;
- (NSData *)data;
@end

__attribute__((noinline))
NSUInteger receive(id<RTCBuffer> buffer) {
    return [buffer data].length;
}

__attribute__((noinline))
NSUInteger unrelated(id<RTCBuffer> buffer) {
    return [buffer data].length + 1;
}

static int gate(void) {
    char byte;
    ssize_t count;
    do { count = read(STDIN_FILENO, &byte, 1); } while (count < 0 && errno == EINTR);
    return count == 1;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 6 || !dlopen(argv[1], RTLD_NOW | RTLD_LOCAL)) return 2;
        Class cls = NSClassFromString(@"LKRTCDataBuffer");
        if (![cls instancesRespondToSelector:@selector(initWithData:isBinary:)]) return 3;
        puts("READY");
        fflush(stdout);
        if (!gate()) return 4;
        for (int i = 2; i < argc; ++i) {
            NSData *payload = [NSData dataWithContentsOfFile:@(argv[i])];
            if (!payload) return 5;
            id<RTCBuffer> buffer = [(id<RTCBuffer>)[cls alloc] initWithData:payload isBinary:YES];
            // Only the second packet comes from the unrelated caller.
            if (i == 3 ? unrelated(buffer) != payload.length + 1
                       : receive(buffer) != payload.length) return 6;
        }
        puts("DONE");
        fflush(stdout);
        return gate() ? 0 : 7;
    }
}
"""

MONITOR = """
from dataclasses import replace
from pathlib import Path
import signal, sys
from unittest.mock import patch
import inkfall

pid, binary, app, uuid, caller = sys.argv[1:]
plan, _, _ = inkfall._discover_plan(Path(app).resolve())
# These offsets were independently verified on the original build. The
# synthetic caller replaces only the app side of the discovered pair below.
if (plan.app_uuid, plan.framework_uuid) == ("3B000574FA693903917C3B52D1965A80",
                                          "15DB18B42AF6A7E995C76F75FABD257A"):
    assert (plan.getter_offset, plan.caller_offset) == (0x1637fc, 0xbd23e8)
plan = replace(plan, app_uuid=uuid, caller_offset=int(caller))
signal.signal(signal.SIGTERM, inkfall._signal_stop)
# The test process is our local fixture, not a signed Skydive executable.
assert inkfall._executable_path(int(pid)) == Path(binary).resolve()
guard = inkfall._start_watchdog(int(pid))
try:
    with patch.object(inkfall, "_check_running"):
        inkfall._run(int(pid), Path(binary), plan=plan, watchdog=guard)
finally:
    inkfall._stop_watchdog(guard)
"""


def build_peer(binary):
    subprocess.run(["xcrun", "clang", "-O1", "-fobjc-arc", "-framework", "Foundation",
                    "-x", "objective-c", "-", "-o", binary], input=PEER, text=True, check=True)
    uuid = subprocess.check_output(["xcrun", "dwarfdump", "--uuid", binary], text=True)
    symbols = subprocess.check_output(["xcrun", "nm", binary], text=True)
    header, = re.findall(r"(?m)^([0-9a-f]+)\s+T __mh_execute_header$", symbols)
    code = subprocess.check_output(["xcrun", "otool", "-tvV", binary], text=True)
    receive = code.split("_receive:\n", 1)[1].split("\n_", 1)[0]
    call, = re.findall(r"(?m)^([0-9a-f]+)\s+bl\s+_objc_msgSend\$data$", receive)
    return uuid.split()[1].replace("-", "").upper(), int(call, 16) + 4 - int(header, 16)


def packet(text):
    update = {"op": "ready", "command_id": text,
              "command": {"type": "computer.ink", "tool": "text1", "text": text}}
    return json.dumps({"type": "computer.commands", "updates": [update]},
                      ensure_ascii=False).encode()


def main():
    from test_mock import ROOT, read_until
    sys.path.insert(0, str(ROOT))
    from verification import verify_bundle
    verified_framework = verify_bundle(APP.resolve())

    def listening(line):
        if "listening to Skydive PID" in line:
            return True
        print(line, file=sys.stderr)
        return False

    with tempfile.TemporaryDirectory(prefix="inkfall-getter-") as directory:
        binary = Path(directory) / "getter_peer"
        uuid, caller = build_peer(binary)
        limit = 256 * 1024
        # Leading spaces require a full read. Trailing spaces keep the oversized
        # packet valid if a regression truncates it instead of rejecting it.
        packets = [packet("At limit").rjust(limit), packet("Wrong caller"),
                   packet("Too big").ljust(limit + 1), packet("Still here — ✓")]
        paths = [Path(directory) / str(i) for i in range(len(packets))]
        for path, payload in zip(paths, packets):
            path.write_bytes(payload)

        fixture = subprocess.Popen([binary, verified_framework, *paths], stdin=subprocess.PIPE,
                                   stdout=subprocess.PIPE)
        monitor = None
        try:
            read_until(fixture.stdout, lambda line: line == "READY")
            monitor = subprocess.Popen(
                ["/usr/bin/python3", "-c", MONITOR, str(fixture.pid), binary, APP,
                 uuid, str(caller)], cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            read_until(monitor.stderr, listening, timeout=40)
            fixture.stdin.write(b"G")
            fixture.stdin.flush()
            read_until(fixture.stdout, lambda line: line == "DONE")
            monitor.terminate()
            output, errors = monitor.communicate(timeout=8)
            assert monitor.returncode == 0, errors.decode()
            assert b"LLDB detach failed" not in errors, errors.decode()
            assert b"breakpoint handling to resume count=4 " in errors, errors.decode()
            events = [json.loads(line) for line in output.splitlines()]
            assert [(event["type"], event["text"]) for event in events] == [
                ("assistant_response", "At limit"), ("assistant_response", "Still here — ✓")
            ], events
            fixture.stdin.write(b"Q")
            fixture.stdin.close()
            fixture.wait(timeout=4)
            assert fixture.returncode == 0, fixture.returncode
            print("LiveKit getter, caller filtering, bounded capture and detach passed")
        finally:
            for child in (monitor, fixture):
                if child is not None and child.poll() is None:
                    child.kill()
                    child.wait(timeout=5)


if __name__ == "__main__":
    main()
