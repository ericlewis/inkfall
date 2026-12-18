#!/usr/bin/python3
"""Test workspace observation without starting or attaching to Skydive."""

from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]

FIXTURE = r"""
import Foundation

final class App: NSObject {
    let bundleIdentifier: String?
    let processIdentifier: Int32

    init(_ pid: Int32, bundle: String? = "com.openai.sky.dive") {
        processIdentifier = pid
        bundleIdentifier = bundle
    }
}

// Shadow only the workspace in this build. Changes still go through real KVO.
final class NSWorkspace: NSObject {
    static let shared = NSWorkspace()
    @objc dynamic var runningApplications: [App] = []
}

@main
struct Test {
    @MainActor static func main() {
        let workspace = NSWorkspace.shared
        var changes: [[Int32]] = []
        var monitor: SkydiveMonitor? = SkydiveMonitor {
            MainActor.preconditionIsolated()
            changes.append($0)
        }
        precondition(changes == [[]])
        workspace.runningApplications = [App(-1), App(0), App(90, bundle: nil),
                                         App(1, bundle: "com.openai.sky.dive.helper")]
        workspace.runningApplications = [App(9)]
        workspace.runningApplications = [App(9), App(2), App(9)]
        workspace.runningApplications = [App(2), App(9)]
        workspace.runningApplications = [App(2)]
        workspace.runningApplications = []
        precondition(changes == [[], [9], [2, 9], [2], []])
        withExtendedLifetime(monitor) {}
        monitor = nil
        workspace.runningApplications = [App(4), App(3)]
        precondition(changes.count == 5)
        let next = SkydiveMonitor { changes.append($0) }
        withExtendedLifetime(next) {
            precondition(changes.last == [3, 4])
        }
    }
}
"""


class SkydiveMonitorTests(unittest.TestCase):
    def test_workspace_changes(self):
        with tempfile.TemporaryDirectory(prefix="inkfall-monitor-") as temp:
            fixture = Path(temp) / "Fixture.swift"
            fixture.write_text(FIXTURE)
            binary = Path(temp) / "monitor"
            compiler = ["xcrun", "swiftc", "-parse-as-library", "-swift-version", "5",
                        "-target", "arm64-apple-macosx14.0", "-warnings-as-errors",
                        str(ROOT / "menu/SkydiveMonitor.swift")]
            subprocess.run([*compiler, "-typecheck"], check=True)
            subprocess.run([*compiler, str(fixture), "-o", str(binary)], check=True)
            subprocess.run([str(binary)], check=True, timeout=5, env={})


if __name__ == "__main__":
    unittest.main()
