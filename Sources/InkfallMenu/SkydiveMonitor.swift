import AppKit

protocol RunningApplicationInfo: SendableMetatype {
    var bundleIdentifier: String? { get }
    var processIdentifier: Int32 { get }
}

extension NSRunningApplication: RunningApplicationInfo {}

@MainActor
final class SkydiveMonitor {
    private var observation: NSKeyValueObservation?
    private var lastPIDs: [Int32]?

    convenience init(onChange: @escaping @MainActor ([Int32]) -> Void) {
        self.init(
            observing: NSWorkspace.shared,
            keyPath: \.runningApplications,
            read: { NSWorkspace.shared.runningApplications },
            onChange: onChange
        )
    }

    init<Source: NSObject, App: RunningApplicationInfo>(
        observing source: Source,
        keyPath: KeyPath<Source, [App]>,
        read: @escaping @MainActor () -> [App],
        onChange: @escaping @MainActor ([Int32]) -> Void
    ) {
        // Launch and termination notifications can skip background apps. This
        // list changes on the main run loop, with an initial snapshot at registration.
        observation = source.observe(keyPath, options: [.initial]) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let pids = Set(
                    read().compactMap { app -> Int32? in
                        guard app.bundleIdentifier == "com.openai.sky.dive" else { return nil }
                        let pid = app.processIdentifier
                        return pid > 0 ? pid : nil
                    }
                ).sorted()
                guard pids != self.lastPIDs else { return }
                self.lastPIDs = pids
                onChange(pids)
            }
        }
    }
}
