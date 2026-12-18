"""Resolve the two arm64 PCs for Inkfall before attaching to the running app."""

from dataclasses import dataclass
from pathlib import Path
import re
import struct
import subprocess


@dataclass(frozen=True)
class CapturePlan:
    app_uuid: str
    framework_uuid: str
    getter_offset: int   # Tail dispatch inside -[LKRTCDataBuffer data].
    caller_offset: int   # Instruction *after* the receive helper's call to data.
    framework_path: Path


def _one(matches, what):
    if len(matches) != 1:
        raise RuntimeError(f"expected exactly one {what}, found {len(matches)}")
    return matches[0]


def _signed(bits, width):
    sign = 1 << (width - 1)
    return (bits ^ sign) - sign


def _branch(pc, word, link=False):
    # BL and B use signed 26-bit displacements in instruction units.
    if word >> 26 == (0b100101 if link else 0b000101):
        return pc + 4 * _signed(word & 0x03ffffff, 26)
    return None


def _slot(pc, page, load, register):
    """Address loaded by ADRP Xn, page; LDR Xregister, [Xn, #imm]."""
    if (page & 0x9f000000 != 0x90000000 or load & 0xffc00000 != 0xf9400000
            or (load >> 5) & 31 != page & 31 or load & 31 != register):
        return None
    pages = ((page >> 5) & 0x7ffff) << 2 | ((page >> 29) & 3)
    return (pc & ~4095) + _signed(pages, 21) * 4096 + ((load >> 10) & 4095) * 8


def _text_base(data):
    # Read only the file-backed __TEXT segment of a thin little-endian arm64
    # Mach-O. Its VM address can differ between the executable and framework.
    if data[:8] != bytes.fromhex("cffaedfe0c000001") or len(data) < 32:
        raise RuntimeError("discovery requires a thin arm64 Mach-O image")
    offset = 32
    for _ in range(struct.unpack_from("<I", data, 16)[0]):
        if offset + 8 > len(data):
            break
        command, size = struct.unpack_from("<II", data, offset)
        if size < 8 or offset + size > len(data):
            break
        if command == 0x19 and size >= 72:  # LC_SEGMENT_64
            name, address, _, file_offset, length = struct.unpack_from("<16s4Q", data, offset + 8)
            if name.rstrip(b"\0") == b"__TEXT" and file_offset == 0 and 0 < length <= len(data):
                return address, length
        offset += size
    raise RuntimeError("missing or invalid __TEXT segment")


class _Image:
    def __init__(self, path):
        self.data = path.read_bytes()
        self.base, self.length = _text_base(self.data)
        # Xcode resolves relative Objective-C methods and chained fixups.
        # Use the actual bindings instead of disassembler comments on stubs.
        report = subprocess.check_output([
            "/usr/bin/xcrun", "dyld_info", "-arch", "arm64", "-uuid", "-objc",
            "-function_starts", "-section", "__DATA", "__objc_selrefs",
            "-section", "__DATA", "__objc_classrefs", "-section", "__DATA_CONST", "__got",
            str(path),
        ], text=True, errors="replace", timeout=15)
        uid = _one(re.findall(r"(?m)^\s*([0-9a-fA-F-]{36})\s*$", report), "image UUID")
        self.uuid = uid.replace("-", "").upper()
        self.methods = re.findall(r"(?m)^\s+(0x[\da-fA-F]+)\s+-\[([^\]]+)\]", report)
        starts = report.partition("-function_starts:")[2].partition("-objc:")[0]
        addresses = [int(s, 16) for s in re.findall(r"(?m)^ +(0x[\da-fA-F]+) +", starts)]
        self.ends = dict(zip(addresses, addresses[1:]))
        self.refs = {int(a, 16): name for a, name in
                     re.findall(r"(?m)^(0x[\da-fA-F]+) +([^\n]+)$", report)}

    def method(self, name):
        address = _one([int(a, 16) for a, n in self.methods if n == name], name)
        if address not in self.ends:
            raise RuntimeError(f"no function bounds for {name}")
        return address

    def word(self, pc):
        offset = pc - self.base
        if pc % 4 or not 0 <= offset <= self.length - 4:
            raise RuntimeError("instruction outside image text")
        return struct.unpack_from("<I", self.data, offset)[0]

    def ref(self, pc, register):
        return self.refs.get(_slot(pc, self.word(pc), self.word(pc + 4), register))

    def sends_message(self, pc):
        # ADRP/LDR via the _objc_msgSend GOT slot, then BR x16 (preserves LR).
        return (pc is not None and self.ref(pc, 16) == "_objc_msgSend"
                and self.word(pc + 8) == 0xd61f0200)

    def calls(self, start):
        for pc in range(start, self.ends[start], 4):
            dest = _branch(pc, self.word(pc), link=True)
            if dest is not None:
                yield pc, dest


def _receive_return(app):
    entry = app.method("_TtC18SkydiveTransceiver15TransceiverPeer dataChannel:didReceiveMessageWithBuffer:")
    # The Objective-C delegate can dispatch directly or through a Swift helper.
    # Restrict the search to the delegate and its immediate local callees.
    functions = {entry} | {dest for _, dest in app.calls(entry) if dest in app.ends}
    sites = [pc for start in functions for pc, dest in app.calls(start)
             if app.ref(dest, 1) == '"data"' and app.sends_message(dest + 8)]
    return _one(sites, "receive-path call to data") + 4


def _getter_dispatch(kit):
    start = kit.method("LKRTCDataBuffer data")
    site = kit.ends[start] - 4
    # Validate the class, the selector and its tail dispatch. The getter must
    # preserve the caller's LR and have already materialized both arguments.
    if (site < start + 20 or kit.ref(site - 8, 1) != '"dataWithBytes:length:"'
            or not kit.sends_message(_branch(site, kit.word(site)))):
        raise RuntimeError("unrecognized LKRTCDataBuffer data tail dispatch")
    body = range(start, site - 8, 4)
    classes = [pc for pc in body if kit.ref(pc, 0) == "_OBJC_CLASS_$_NSData"]
    _one(classes, "NSData class reference in getter")
    # CBZ must select MOV x2, #0. The nonempty path ends in ADD x2, Xn, Xm
    # and jumps over that MOV. Both paths reunite at LDR x3, [Xn, #imm].
    tests = [pc for pc in body if kit.word(pc) >> 24 == 0xb4]
    cbz = _one(tests, "getter empty-buffer branch")
    empty = cbz + 4 * _signed((kit.word(cbz) >> 5) & 0x7ffff, 19)
    adds = [pc for pc in body if kit.word(pc) & 0xffe0fc1f == 0x8b000002]
    add = _one(adds, "getter byte pointer computation")
    length = site - 12
    if (cbz >= add or add + 8 != empty or empty + 4 != length
            or _branch(add + 4, kit.word(add + 4)) != length
            or kit.word(empty) != 0xd2800002
            or kit.word(length) & 0xffc0001f != 0xf9400003
            or any(kit.calls(start))
            or any(kit.word(pc) & 0xfffffc1f == 0xd63f0000 for pc in body)):  # BLR
        raise RuntimeError("unrecognized getter arguments or link register")
    return site


def resolve(app_executable, framework_binary):
    """Discover relative addresses offline. Callers separately enforce the live build pins."""
    app = _Image(Path(app_executable))
    kit = _Image(Path(framework_binary))
    return CapturePlan(app.uuid, kit.uuid, _getter_dispatch(kit) - kit.base,
                       _receive_return(app) - app.base, Path(framework_binary).resolve())
