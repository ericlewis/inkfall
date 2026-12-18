import AppKit

@MainActor
final class SkydiveMonitor {
    private var observation: NSKeyValueObservation?
    private var lastPIDs: [Int32]?

    init(onChange: @escaping ([Int32]) -> Void) {
        // Launch and termination notifications can skip background apps. This
        // list changes on the main run loop, with an initial snapshot at registration.
        observation = NSWorkspace.shared.observe(\.runningApplications, options: [.initial]) {
            [weak self] workspace, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let pids = Set(workspace.runningApplications.compactMap { app -> Int32? in
                    guard app.bundleIdentifier == "com.openai.sky.dive" else { return nil }
                    let pid = app.processIdentifier
                    return pid > 0 ? pid : nil
                }).sorted()
                guard pids != self.lastPIDs else { return }
                self.lastPIDs = pids
                onChange(pids)
            }
        }
    }
}
