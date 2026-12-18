import Foundation

// One watch per playback. Hardware queries run away from request handling.
// Replacing the watch makes queued completions for the old playback inert.
final class PlaybackRoute: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "inkfall.output-route")
    private let pid: pid_t
    private let provider: HeadphoneRouteProvider
    private var output: HeadphoneRoute?
    private var remove: (@Sendable () -> Void)?

    init(pid: pid_t, provider: HeadphoneRouteProvider = .system) {
        self.pid = pid
        self.provider = provider
    }

    func start(_ report: @escaping @Sendable (Bool) -> Void) {
        // The player can signal before its device starts rendering. Give it
        // a moment to start without holding up speech or normal barge-in.
        Self.queue.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
            guard let self, let route = self.provider.current(for: self.pid) else {
                DispatchQueue.main.async { report(false) }
                return
            }
            self.remove = route.observe(on: Self.queue) { [weak self] in
                self?.output = nil
                DispatchQueue.main.async { report(false) }
            }
            // Cover a device change during listener registration.
            let valid = self.remove != nil && self.provider.current(for: self.pid) == route
            if valid { self.output = route }
            DispatchQueue.main.async { report(valid) }
        }
    }

    func confirm(_ report: @escaping @Sendable (Bool) -> Void) {
        Self.queue.async { [weak self] in
            guard let self, let output = self.output else { return }
            let valid = self.provider.current(for: self.pid) == output
            DispatchQueue.main.async { report(valid) }
        }
    }

    deinit {
        if let remove { Self.queue.async { remove() } }
    }
}
