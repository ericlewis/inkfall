import Foundation

// Linked only into MockVoiceService. Production has no route override.
struct HeadphoneOutput: Equatable {
    let player: pid_t
    static let scenario = ProcessInfo.processInfo.environment["TEST_FAULT"]!
    static let removed = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TEST_DIRECTORY"]!)
        .appendingPathComponent("headphones-unplugged")

    static func current(for pid: pid_t) -> Self? {
        guard scenario != "voice-speaker", !FileManager.default.fileExists(atPath: removed.path) else { return nil }
        return Self(player: pid)
    }

    func observe(on queue: DispatchQueue, changed: @escaping () -> Void) -> (() -> Void)? {
        if Self.scenario == "voice-no-listener" { return nil }
        if Self.scenario == "voice-route-change" {
            queue.asyncAfter(deadline: .now() + 0.1) { changed() }
        }
        return {}
    }
}
