#!/usr/bin/python3
"""Run the menu model in a temporary bundle with a silent service and workspace."""

import json
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]

SERVICE = r'''#!/usr/bin/python3
import json, os, sys, time
from pathlib import Path

assert sys.argv[1:4] == ["--unsafe-live", "--service", "--pid"]
assert len(sys.argv) == 5 and "ELEVENLABS_API_KEY" not in os.environ
pid = int(sys.argv[4])
log = Path(__file__).with_name("events")

def record(event):
    with log.open("a") as file:
        print(json.dumps([pid, event]), file=file)

record("started")
for line in sys.stdin:
    command = json.loads(line)
    if command.get("tts") == "elevenlabs":
        assert command.pop("api_key") == "test-only"
    record(command)
    if pid == 53:
        print('{"state":"error"}', flush=True)
        continue
    if pid == 54:
        os.close(0)
        print('{"state":"listening"}', flush=True)
        # Status EOF can arrive before capture finishes detaching.
        os.close(1)
        time.sleep(0.25)
        break
    state = "muted" if command["type"] == "stop_speaking" else "listening"
    print('{"state":', end="", flush=True)
    time.sleep(0.01)
    print(json.dumps(state) + "}", flush=True)
time.sleep(0.08)
record("finished")
'''

HARNESS = r"""
import Foundation

final class UserDefaults {
    static let standard = UserDefaults()
    var values: [String: Any] = [:]
    func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    func object(forKey key: String) -> Any? { values[key] }
    func string(forKey key: String) -> String? { values[key] as? String }
    func set(_ value: Any, forKey key: String) { values[key] = value }
}

struct LocalVoice {
    static func installed() -> [LocalVoice] {
        precondition(!Thread.isMainThread)
        return [LocalVoice()]
    }
}

@MainActor final class SkydiveMonitor {
    static var publish: (([Int32]) -> Void)?
    init(onChange: @escaping ([Int32]) -> Void) {
        Self.publish = onChange
        onChange([51])
    }
}

@main @MainActor
struct Test {
    static func until(_ condition: () -> Bool, line: Int = #line) async {
        for _ in 0..<300 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        fatalError("Timeout at line \(line)")
    }

    static func main() async {
        let model = MenuModel()
        let show = SkydiveMonitor.publish!
        await until { model.voices.count == 1 }
        precondition(!model.active && !model.autoConnect && model.bargeIn && !model.cloud)
        model.connect(pid: 999)
        show([51, 52])
        model.autoConnect = true
        precondition(!model.active)
        show([51])
        precondition(model.active && !model.ready)
        await until { model.ready }
        model.localVoice = "Amélie (French (Canada))"
        model.bargeIn = false
        model.useElevenLabs(voice: "bad/id", key: "test-only")
        precondition(!model.cloud && model.error != nil)
        model.useElevenLabs(voice: "example-id", key: "test-only")
        precondition(model.cloud && model.error == nil)
        let defaults = UserDefaults.standard.values
        precondition(Set(defaults.keys) == ["autoConnect", "localVoice", "bargeIn"])
        model.useLocal()
        model.stopSpeaking()
        await until { model.muted }
        model.disconnect()
        model.connect(pid: 51)
        await until { !model.active }
        show([51, 52])
        show([51])
        precondition(!model.active)
        model.connect(pid: 51)
        await until { model.ready }
        show([52])
        await until { model.ready }
        show([53])
        await until { !model.active && model.error != nil }
        show([53, 54])
        show([53])
        precondition(!model.active)
        show([54])
        await until { model.ready }
        model.bargeIn = true  // The service has closed stdin.
        await until { !model.active }
        let log = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/events")
        let events = try! String(contentsOf: log, encoding: .utf8)
        precondition(events.hasSuffix("[54, \"finished\"]\n"))
        // A clean exit can beat the workspace removal notification.
        precondition(model.error == nil)
        show([])
        precondition(model.error == nil)
        model.bargeIn = false
        model.useElevenLabs(voice: "example-id", key: "test-only")
        let next = MenuModel()
        precondition(!next.cloud && next.localVoice == model.localVoice && !next.bargeIn)
        precondition(next.autoConnect && next.active)
        await until { next.ready }
        next.autoConnect = false
        SkydiveMonitor.publish?([])
        await until { !next.active }
    }
}
"""


class MenuModelTests(unittest.TestCase):
    def test_commands_and_lifecycle(self):
        with tempfile.TemporaryDirectory(prefix="inkfall-menu-") as temp:
            contents = Path(temp) / "Test Menu.app/Contents"
            binary = contents / "MacOS/TestMenu"
            service = contents / "Helpers/inkfall"
            binary.parent.mkdir(parents=True)
            service.parent.mkdir()
            (contents / "Info.plist").write_bytes(plistlib.dumps(
                {"CFBundleExecutable": binary.name, "CFBundleIdentifier": "test.inkfall.menu"}))
            service.write_text(SERVICE)
            service.chmod(0o700)
            harness = Path(temp) / "Test.swift"
            harness.write_text(HARNESS)
            subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "5",
                            "-target", "arm64-apple-macosx14.0", "-warnings-as-errors",
                            ROOT / "menu/MenuModel.swift", harness, "-o", binary], check=True)
            subprocess.run([binary], check=True, timeout=15, env={"ELEVENLABS_API_KEY": "unused"})
            events = [json.loads(line) for line in service.with_name("events").read_text().splitlines()]
            self.assertEqual([row for row in events if isinstance(row[1], str)], [
                [pid, event] for pid in [51, 51, 52, 53, 54, 51] for event in ["started", "finished"]])
            initial = {"type": "configure", "tts": "say", "voice": "", "barge_in": True}
            local = dict(initial, voice="Amélie (French (Canada))")
            uninterrupted = dict(local, barge_in=False)
            cloud = dict(uninterrupted, voice="example-id", tts="elevenlabs")
            self.assertEqual([event for _, event in events[1:7]],
                             [initial, local, uninterrupted, cloud, uninterrupted, {"type": "stop_speaking"}])
            self.assertEqual(events[-2], [51, uninterrupted])


if __name__ == "__main__":
    unittest.main()
