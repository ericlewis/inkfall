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
struct MonitorTests {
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
        print("Workspace monitor tests passed")
    }
}
