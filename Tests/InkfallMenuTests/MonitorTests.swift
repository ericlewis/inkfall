import Foundation
@testable import InkfallMenuKit
import Testing

private final class FakeApp: NSObject, RunningApplicationInfo {
    let bundleIdentifier: String?
    let processIdentifier: Int32

    init(_ pid: Int32, bundle: String? = "com.openai.sky.dive") {
        processIdentifier = pid
        bundleIdentifier = bundle
    }
}

// Changes still go through real KVO.
private final class FakeWorkspace: NSObject {
    @objc dynamic var runningApplications: [FakeApp] = []
}

@Suite("Skydive Monitor")
struct MonitorTests {
    @Test @MainActor func workspaceObservation() {
        let workspace = FakeWorkspace()
        var changes: [[Int32]] = []
        var monitor: SkydiveMonitor? = SkydiveMonitor(
            observing: workspace,
            keyPath: \.runningApplications,
            read: { workspace.runningApplications }
        ) {
            MainActor.preconditionIsolated()
            changes.append($0)
        }
        #expect(changes == [[]])
        workspace.runningApplications = [FakeApp(-1), FakeApp(0), FakeApp(90, bundle: nil),
                                         FakeApp(1, bundle: "com.openai.sky.dive.helper")]
        workspace.runningApplications = [FakeApp(9)]
        workspace.runningApplications = [FakeApp(9), FakeApp(2), FakeApp(9)]
        workspace.runningApplications = [FakeApp(2), FakeApp(9)]
        workspace.runningApplications = [FakeApp(2)]
        workspace.runningApplications = []
        #expect(changes == [[], [9], [2, 9], [2], []])
        withExtendedLifetime(monitor) {}
        monitor = nil
        workspace.runningApplications = [FakeApp(4), FakeApp(3)]
        #expect(changes.count == 5)
        let next = SkydiveMonitor(
            observing: workspace,
            keyPath: \.runningApplications,
            read: { workspace.runningApplications }
        ) { changes.append($0) }
        withExtendedLifetime(next) {
            #expect(changes.last == [3, 4])
        }
    }
}
