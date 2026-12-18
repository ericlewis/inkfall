import Foundation

// The service supplies a fresh token for each audible stretch of playback.
// An orb that lights up as the speaker starts is ambiguous. Leave that
// playback to ordinary request events instead of stopping our own output.
package struct VoiceWindow {
    private enum State {
        case initial
        case settling(UInt64)
        case ready
        case confirming(UInt64)
        case finished
    }
    package enum Observation { case baseline, candidate, ambiguous }

    package private(set) var token: UInt64 = 0
    private var state = State.initial
    package private(set) var observation: Observation?

    package init(token: UInt64 = 0) {
        self.token = token
    }

    package var active: Bool {
        if case .finished = state { return false }
        return token != 0
    }

    package mutating func select(_ value: UInt64) {
        if token != value { self = VoiceWindow(token: value) }
    }

    // Recheck on the next ordinary receive stop. Never suspend the target
    // with a timer, and never infer quiet or speech from a missing redraw.
    package func needsConfirmation(at nanos: UInt64) -> Bool {
        switch state {
        case .settling(let low): return nanos >= low && nanos - low >= 450_000_000
        case .confirming(let rise): return nanos >= rise && nanos - rise >= 90_000_000
        default: return false
        }
    }

    package mutating func sample(_ speaking: Bool, at nanos: UInt64) -> UInt64? {
        observation = nil
        guard active else { return nil }
        switch (state, speaking) {
        case (.initial, false), (.confirming, false):
            state = .settling(nanos)
        case (.settling, false):
            if needsConfirmation(at: nanos) {
                state = .ready
                observation = .baseline
            }
        case (.initial, true), (.settling, true):
            state = .finished
            observation = .ambiguous
        case (.ready, true):
            state = .confirming(nanos)
            observation = .candidate
        case (.confirming(let rise), true):
            guard needsConfirmation(at: nanos) else { return nil }
            state = .finished
            if nanos - rise <= 750_000_000 { return token }
            observation = .ambiguous
        default: break
        }
        return nil
    }
}
