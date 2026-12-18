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
        uid = _one(re.findall(r"(?im)^\s*([a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12})\s*$",
                              report), "image UUID")
        self.uuid = uid.replace("-", "").upper()
        if not int(self.uuid, 16):
            raise RuntimeError("zero image UUID")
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

    def stub(self, pc, symbol):
        # Only x16 may be written before BR x16. Preserve arguments and LR.
        return (pc is not None and self.word(pc) & 31 == 16 and self.ref(pc, 16) == symbol
                and self.word(pc + 8) == 0xd61f0200)

    def calls(self, start):
        for pc in range(start, self.ends[start], 4):
            dest = _branch(pc, self.word(pc), link=True)
            if dest is not None:
                yield pc, dest


def _verify_receiver(app, start, call, argument):
    """Require x0 to carry the incoming buffer on every supported path to BL."""
    # Track only register copies. A join retains only copies common to both
    # paths. Reject loops, spills that need reloading and unfamiliar opcodes.
    paths = {start: {argument}}
    for pc in range(start, app.ends[start], 4):
        word = app.word(pc)
        jump = _branch(pc, word)
        if word & 0xff000000 == 0x54000000 or word & 0x7e000000 == 0x34000000:  # B.cond / CBZ
            jump = pc + 4 * _signed((word >> 5) & 0x7ffff, 19)
        elif word & 0x7e000000 == 0x36000000:  # TBZ / TBNZ
            jump = pc + 4 * _signed((word >> 5) & 0x3fff, 14)
        # A path after the call must not re-enter with a different receiver.
        if (jump is not None and start <= jump <= min(pc, call)) or word & 0xfffffc1f == 0xd61f0000:
            raise RuntimeError("unsupported receive-path loop or indirect jump")
        if pc >= call or pc not in paths:
            continue
        copies = paths.pop(pc)
        rd, rn, rm = word & 31, (word >> 5) & 31, (word >> 16) & 31
        target = _branch(pc, word, link=True)
        successors = (pc + 4,)
        if word & 0xffe0ffe0 == 0xaa0003e0:  # MOV Xd, Xm
            if rm in copies and rd != 31:
                copies.add(rd)
            else:
                copies.discard(rd)
        elif target is not None or word & 0xfffffc1f == 0xd63f0000:  # BL / BLR
            retained = 0 in copies and app.stub(target, "_objc_retain")
            copies.intersection_update(range(19, 29))  # callee-saved registers
            if retained:
                copies.add(0)
        elif jump is not None:
            successors = (jump,) if _branch(pc, word) is not None else (pc + 4, jump)
        elif rn == 31 and word & 0xffc00000 in (0xa9800000, 0xa9000000, 0x6d800000):
            pass  # STP to the stack
        elif (word & 0x9f000000 == 0x90000000  # ADRP
              or word & 0x1f000000 in (0x11000000, 0x12000000, 0x0b000000)  # ALU
              or word & 0x3b000000 == 0x39000000  # single load/store, unsigned offset
              or word & 0x3b200c00 in (0x38000000, 0x38200800)):  # unscaled/register offset
            copies.discard(rd)  # conservatively treat Rt as written, even on stores
        else:
            raise RuntimeError("unsupported receive-path instruction")
        for dest in successors:
            if start <= dest <= call:
                paths[dest] = paths.get(dest, copies) & copies
    if 0 not in paths.get(call, ()):
        raise RuntimeError("unverified receive-path buffer argument")


def _receive_return(app):
    entry = app.method("_TtC18SkydiveTransceiver15TransceiverPeer dataChannel:didReceiveMessageWithBuffer:")
    # The Objective-C delegate can dispatch directly or through a Swift helper.
    # Restrict the search to the delegate and its immediate local callees.
    paths = [(None, entry)] + [(pc, dest) for pc, dest in app.calls(entry) if dest in app.ends]
    sites = [(via, start, pc, dest) for via, start in paths for pc, dest in app.calls(start)
             if app.ref(dest, 1) == '"data"']
    via, start, pc, dest = _one(sites, "receive-path call to data")
    if (app.word(dest) & 31 not in (1, *range(8, 18))
            or not app.stub(dest + 8, "_objc_msgSend") or pc + 4 >= app.ends[start]):
        raise RuntimeError("unverified receive-path data dispatch")
    if via is not None:
        _verify_receiver(app, entry, via, 3)  # delegate's second Objective-C argument
    _verify_receiver(app, start, pc, 0 if via is not None else 3)
    return pc + 4


def _getter_dispatch(kit):
    start = kit.method("LKRTCDataBuffer data")
    site = kit.ends[start] - 4
    # Accept only the known leaf shape. Binding addresses, register allocation
    # and field offsets can move. No other instructions may change x0–x3 or LR.
    if (site != start + 56 or kit.ref(start + 4, 0) != "_OBJC_CLASS_$_NSData"
            or kit.ref(site - 8, 1) != '"dataWithBytes:length:"'
            or not kit.stub(_branch(site, kit.word(site)), "_objc_msgSend")):
        raise RuntimeError("unrecognized LKRTCDataBuffer data tail dispatch")
    words = [kit.word(pc) for pc in range(start, site, 4)]
    buf, data, offset = (words[i] & 31 for i in (0, 4, 7))

    def load(i, dst, src):
        return words[i] & 0xffc003ff == 0xf9400000 | (src << 5) | dst

    if (len({buf, data, offset}) != 3
            or any(r not in range(8, 18) for r in (buf, data, offset, words[1] & 31))
            or words[1] & 31 == buf or words[12] & 31 not in (1, *range(8, 18))
            or words[0] != 0xaa0003e0 | buf  # MOV buf, x0
            or not load(3, buf, buf) or not load(4, data, buf)
            or words[5] != 0xb40000a0 | data  # CBZ data, empty
            or not load(6, data, data) or not load(7, offset, buf)
            or words[8] != 0x8b000002 | (data << 5) | (offset << 16)  # ADD x2, data, offset
            or words[9:11] != [0x14000002, 0xd2800002]  # B length / empty: MOV x2, #0
            or not load(11, 3, buf)
            or len({words[i] >> 10 for i in (4, 7, 11)}) != 3):
        raise RuntimeError("unrecognized getter arguments or link register")
    return site


def resolve(app_executable, framework_binary):
    """Discover verified relative addresses offline. Callers check signing identity."""
    app = _Image(Path(app_executable))
    # Reject missing protocol markers even when the getter is unchanged.
    for marker in (b"computer.commands", b"command_id", b"text1", b"upsert_tasks", b"spoken_summary"):
        if app.data.find(b"\0" + marker + b"\0", 0, app.length) < 0:
            raise RuntimeError("missing Skydive event marker: " + marker.decode("ascii"))
    kit = _Image(Path(framework_binary))
    return CapturePlan(app.uuid, kit.uuid, _getter_dispatch(kit) - kit.base,
                       _receive_return(app) - app.base, Path(framework_binary).resolve())
