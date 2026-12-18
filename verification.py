"""Verify signed Skydive images and their process mappings without a debugger."""

import os
from pathlib import Path
import subprocess


_APP_ID = "com.openai.sky.dive"
_FRAMEWORK_ID = "io.livekit.LiveKitWebRTC"
_DEVELOPER_ID = (
    'anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists '
    'and certificate leaf[field.1.2.840.113635.100.6.1.13] exists '
    'and certificate leaf[subject.OU] = "2DC432GLL2"'
)


def _check(command, description):
    try:
        return subprocess.check_output(command, stderr=subprocess.DEVNULL, timeout=10)
    except (OSError, subprocess.SubprocessError) as error:
        raise RuntimeError(f"cannot verify {description}") from error


def _signature(target, identifier):
    # A decimal PID requests dynamic validation. Verbose adds a static check.
    mode = "--verbose" if isinstance(target, int) else "--deep"
    _check(["/usr/bin/codesign", "--verify", "--strict", mode,
            f'-R=identifier "{identifier}" and {_DEVELOPER_ID}', str(target)],
           f"{identifier} signature for {target}")


def verify_bundle(executable: Path) -> Path:
    """Verify both identities and return the exact framework binary to inspect."""
    if (executable.parts[-4:] != ("Skydive.app", "Contents", "MacOS", "Skydive")
            or executable.resolve(strict=True) != executable or not executable.is_file()):
        raise RuntimeError("expected the canonical Skydive.app executable")
    bundle = executable.parents[2]
    _signature(bundle, _APP_ID)
    root = bundle / "Contents/Frameworks/LiveKitWebRTC.framework"
    framework = (root / "LiveKitWebRTC").resolve(strict=True)
    if root not in framework.parents or framework.name != "LiveKitWebRTC" or not framework.is_file():
        raise RuntimeError("expected LiveKitWebRTC inside the signed Skydive framework")
    _signature(framework, _FRAMEWORK_ID)
    return framework


def _mapping(path):
    # lsof -F0 emits NUL-terminated fields and a newline after each record.
    info = path.stat()
    return f"ftxt\0D{info.st_dev:#x}\0i{info.st_ino}\0n".encode() + os.fsencode(path)


def verify_running(pid: int, executable: Path, framework: Path) -> None:
    """Require both signed files to be mapped into the selected live process."""
    if pid <= 0:
        raise RuntimeError("expected a positive Skydive PID")
    _signature(pid, _APP_ID)
    output = _check(["/usr/sbin/lsof", "-a", "-nP", "-p", str(pid), "-d", "txt",
                     "-F0fDin", str(executable), str(framework)], "Skydive process mappings")
    records = output.split(b"\0\n")
    expected = {_mapping(executable), _mapping(framework)}
    if (len(records) != 4 or records[0] != f"p{pid}".encode() or records[-1]
            or len(expected) != 2 or set(records[1:3]) != expected):
        raise RuntimeError("Skydive process mappings differ from the verified images")
