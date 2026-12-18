import Foundation
import InkfallCLI

// Linked only into MockVoiceService. Production has no route override.
enum MockHeadphones {
    private static let scenario = ProcessInfo.processInfo.environment["TEST_FAULT"]!
    private static let removed = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TEST_DIRECTORY"]!)
        .appendingPathComponent("headphones-unplugged")

    static let provider = HeadphoneRouteProvider { pid in
        guard scenario != "voice-speaker", !FileManager.default.fileExists(atPath: removed.path) else { return nil }
        return HeadphoneRoute(token: pid) { queue, changed in
            if scenario == "voice-no-listener" { return nil }
            if scenario == "voice-route-change" {
                queue.asyncAfter(deadline: .now() + 0.1) { changed() }
            }
            return {}
        }
    }
}
