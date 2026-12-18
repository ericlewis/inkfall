import Foundation

// The service supplies a fresh token for each audible stretch of playback.
// An orb that lights up as the speaker starts is ambiguous. Leave that
// playback to ordinary request events instead of stopping our own output.
struct VoiceWindow {
    private enum State {
        case initial, settling(UInt64), ready, confirming(UInt64), finished
    }
    enum Observation { case baseline, candidate, ambiguous }

    private(set) var token: UInt64 = 0
    private var state = State.initial
    private(set) var observation: Observation?

    var active: Bool {
        if case .finished = state { return false }
        return token != 0
    }

    mutating func select(_ value: UInt64) {
        if token != value { self = VoiceWindow(token: value) }
    }

    // Recheck on the next ordinary receive stop. Never suspend the target
    // with a timer, and never infer quiet or speech from a missing redraw.
    func needsConfirmation(at time: UInt64) -> Bool {
        switch state {
        case .settling(let low): return time >= low && time - low >= 450_000_000
        case .confirming(let rise): return time >= rise && time - rise >= 90_000_000
        default: return false
        }
    }

    mutating func sample(_ speaking: Bool, at time: UInt64) -> UInt64? {
        observation = nil
        guard active else { return nil }
        switch (state, speaking) {
        case (.initial, false), (.confirming, false):
            state = .settling(time)
        case (.settling, false):
            if needsConfirmation(at: time) {
                state = .ready
                observation = .baseline
            }
        case (.initial, true), (.settling, true):
            state = .finished
            observation = .ambiguous
        case (.ready, true):
            state = .confirming(time)
            observation = .candidate
        case (.confirming(let rise), true):
            guard needsConfirmation(at: time) else { return nil }
            state = .finished
            if time - rise <= 750_000_000 { return token }
            observation = .ambiguous
        default: break
        }
        return nil
    }
}
