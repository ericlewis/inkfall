import Foundation

@main
enum SkydiveBarTests {
    static func main() {
        let panel = CGRect(x: 502, y: 6, width: 509, height: 116)
        let setup = CGRect(x: 558, y: 0, width: 397, height: 170)
        let canvas = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let visible = CGRect(x: 0, y: 0, width: 1512, height: 948)
        let fallback = SkydiveBar.knownPanel(in: [canvas, panel, setup], level: 104)!
        let row = CGRect(x: 636.5, y: 46, width: 240, height: 36)
        let expanded = CGRect(x: 541.5, y: 46, width: 430, height: 36)
        precondition(fallback.bounds == expanded)
        let listening = CGRect(x: 502, y: 6, width: 509, height: 157)
        let thinking = CGRect(x: 502, y: 6, width: 509, height: 191)
        let voiceInput = CGRect(x: 502, y: 6, width: 509, height: 150)
        // The same window grew downwards when the user opened Talk or type.
        // Keep the button on the text row, outside the 14-point blue outline.
        for moving in [false, true] {
            let anchor = SkydiveBar.resolve(in: [voiceInput, setup], level: 104, moving: moving) { nil }
            precondition(anchor?.bounds == expanded, "lost the 150-point Talk or type field")
            let frame = anchor?.buttonFrame(primaryHeight: 982, visible: [visible])
            precondition(frame == CGRect(x: 991.5, y: 900, width: 36, height: 36))
        }
        precondition(SkydiveBar.matchesWindow(voiceInput.offsetBy(dx: 0.5, dy: -0.5), in: [voiceInput, setup]))
        precondition(SkydiveBar.knownPanel(in: [voiceInput, panel], level: 104) == nil)
        precondition(!SkydiveBar.matchesWindow(setup, in: [setup, listening]))
        precondition(!SkydiveBar.matchesWindow(canvas, in: [canvas, panel]))
        for orb in [listening, thinking] {
            precondition(!SkydiveBar.matchesWindow(orb, in: [orb, setup]))
            precondition(SkydiveBar.knownPanel(in: [orb], level: 104) == nil)
            for moving in [false, true] {
                for windows in [[orb, setup, canvas], [orb, panel], [panel, orb]] {
                    let anchor = SkydiveBar.resolve(in: windows, level: 104, moving: moving) {
                        fatalError("orb queried AX or used a stale field")
                    }
                    precondition(anchor == nil)
                }
            }
        }
        for rate in [60, 120] {
            checkDrag(panel: panel, screen: visible, fps: rate)
            checkDrag(panel: voiceInput, screen: visible, fps: rate)
        }
        precondition(SkydiveBar.knownPanel(in: [listening, thinking], level: 104) == nil)
        precondition(SkydiveBar.knownPanel(in: [listening.insetBy(dx: 0, dy: 1)], level: 104) == nil)
        precondition(SkydiveBar.knownPanel(in: [], level: 104) == nil)
        precondition(SkydiveBar.knownPanel(in: [panel, panel], level: 104) == nil)
        let mic = CGRect(x: 846.5, y: 52, width: 24, height: 24)
        let small = mic.insetBy(dx: 8, dy: 8)
        let idle = SkydiveBar.inputRow(row, buttons: [small, mic], level: 104)!
        let busy = SkydiveBar.inputRow(row, buttons: [mic.offsetBy(dx: -30, dy: 0), mic], level: 104)!
        let voiceIdle = SkydiveBar.resolve(in: [voiceInput, setup], level: 104) { idle }
        precondition(voiceIdle?.buttonFrame(primaryHeight: 982, visible: [visible]) ==
                     CGRect(x: 896.5, y: 900, width: 36, height: 36))
        let stale = SkydiveBar(bounds: row.offsetBy(dx: 0, dy: 37), level: 104, loading: true)
        precondition(SkydiveBar.resolve(in: [voiceInput], level: 104) { stale }?.bounds == expanded)
        precondition(!idle.loading && busy.loading)
        let samples = [busy, nil, busy].map { value in
            SkydiveBar.resolve(in: [panel], level: 104) { value }
        }
        precondition(samples.compactMap { $0?.bounds } == [row, expanded, row])
        precondition(samples.compactMap { $0?.loading } == [true, false, true])
        precondition(SkydiveBar.resolve(in: [panel, panel], level: 104) { nil } == nil)
        precondition(SkydiveBar.resolve(in: [canvas, setup], level: 104) { fatalError("unexpected AX lookup") } == nil)
        var tracker = SkydiveBar.Tracker()
        precondition(tracker.shouldHide(nil, at: 0))
        precondition(tracker.poll(at: 0.05, mouseDown: true) == .skip)
        // Keep the one-frame retry for a transient miss during movement.
        // A real switch to the orb must hide the control and forget the old width.
        precondition(!tracker.shouldHide(fallback, at: 1))
        precondition(tracker.poll(at: 1.01, mouseDown: true) == .moving)
        precondition(!tracker.shouldHide(nil, at: 1.02))
        precondition(tracker.poll(at: 1.03, mouseDown: false) == .moving)
        precondition(!tracker.shouldHide(fallback, at: 1.04))
        let sequence = [panel, listening, listening, thinking, panel].enumerated().map { i, host in
            let bar = SkydiveBar.resolve(in: [host], level: 104) { idle }
            return tracker.shouldHide(bar, at: 1.05 + Double(i) * 0.05)
        }
        precondition(sequence == [false, false, true, true, false])
        precondition(SkydiveBar.inputRow(row, buttons: [small], level: 104) == nil)
        let rect = CGRect(x: 882.5, y: 900, width: 36, height: 36)
        for bar in [idle, busy] {
            precondition(bar.buttonFrame(primaryHeight: 982, visible: [visible]) == rect)
        }
        let compact = SkydiveBar.resolve(in: [panel], level: 104) { idle }!
        precondition(compact.position == fallback.position)
        checkInput(panel: panel, visible: visible, fallback: fallback)
        checkFieldTracking(panel: panel, screen: visible, outline: 0)
        checkFieldTracking(panel: voiceInput, screen: visible, outline: 14)
        checkCloudTransition(panel: panel, voiceInput: voiceInput, orb: listening, screen: visible)
        // The secondary display is left of the primary and 100 points higher.
        let other = visible.offsetBy(dx: -1512, dy: 100)
        let moved = SkydiveBar(bounds: row.offsetBy(dx: -1512, dy: -100), level: 104, loading: false)
        tracker = SkydiveBar.Tracker()
        _ = tracker.shouldHide(idle, at: 2)
        precondition(tracker.poll(at: 2.05, mouseDown: false) == .skip)
        _ = tracker.shouldHide(moved, at: 2.15)
        precondition(tracker.poll(at: 2.16, mouseDown: false) == .moving)
        precondition(moved.buttonFrame(primaryHeight: 982, visible: [visible, other]) ==
                     rect.offsetBy(dx: -1512, dy: 100))
        precondition(moved.buttonFrame(primaryHeight: 982, visible: [visible]) == nil)
        precondition(idle.buttonFrame(primaryHeight: 982, visible: [CGRect(x: 630, y: 880, width: 250, height: 80)]) == nil)
        let edge = SkydiveBar(bounds: row.offsetBy(dx: 620, dy: 0), level: 104, loading: false)
        let flipped = edge.buttonFrame(primaryHeight: 982, visible: [visible])
        precondition(flipped?.maxX == edge.bounds.minX - 6)
        print("Skydive button placement and state tests passed")
    }

    private static func checkInput(panel: CGRect, visible: CGRect, fallback: SkydiveBar) {
        let safe = fallback.buttonFrame(primaryHeight: 982, visible: [visible])!
        precondition(safe == CGRect(x: 977.5, y: 900, width: 36, height: 36))
        // In the 1018 × 232 px screenshot the input ends at x=939 px.
        // The former fallback put the waveform center 71 pt inside it.
        precondition((safe.minX - panel.minX) * 2 == 939 + 12)
        for width in stride(from: CGFloat(240), through: 430, by: 0.5) {
            let field = CGRect(x: panel.midX - width / 2, y: panel.midY - 18, width: width, height: 36)
            let stop = CGRect(x: field.maxX - 30, y: field.midY - 12, width: 24, height: 24)
            let mic = stop.offsetBy(dx: -30, dy: 0)
            let ax = SkydiveBar.inputRow(field, buttons: [mic, stop], level: 104)!
            let precise = SkydiveBar.resolve(in: [panel], level: 104) { ax }!
            precondition(precise.buttonFrame(primaryHeight: 982, visible: [visible])!.minX == field.maxX + 6)
            precondition(safe.minX >= field.maxX + 6)
        }
        for index in 1...120 {
            let dx = CGFloat(index) * 2
            let dy = CGFloat(index)
            let moved = panel.offsetBy(dx: dx, dy: dy)
            let anchor = SkydiveBar.resolve(in: [moved], level: 104, moving: true) {
                fatalError("queried AX during a drag")
            }!
            let frame = anchor.buttonFrame(primaryHeight: 982, visible: [visible])
            precondition(frame == safe.offsetBy(dx: dx, dy: -dy))
        }
        let edge = panel.offsetBy(dx: 600, dy: 0)
        let flipped = SkydiveBar.knownPanel(in: [edge], level: 104)!
        precondition(flipped.buttonFrame(primaryHeight: 982, visible: [visible])!.maxX == flipped.bounds.minX - 6)
    }

    private static func checkCloudTransition(panel: CGRect, voiceInput: CGRect, orb: CGRect, screen: CGRect) {
        var tracker = SkydiveBar.Tracker()
        var time = 0.0
        func show(_ windows: [CGRect], hit: Bool = true) -> CGRect? {
            time += 0.3
            let sample = SkydiveBar.resolve(in: windows, level: 104, moving: true, windowNumber: 91) {
                fatalError("transition must not need AX")
            }
            let bar = sample.map { raw in
                tracker.fit(raw, at: time, moving: true, primaryHeight: 982, visible: [screen]) { point in
                    precondition(point.y == 982 - panel.minY - 58)
                    return hit && abs(point.x - panel.midX) <= 120 ? 91 : 0
                }
            }
            _ = tracker.shouldHide(bar, at: time)
            return bar?.buttonFrame(primaryHeight: 982, visible: [screen])
        }
        let standard = show([panel])!
        let voice = standard.offsetBy(dx: 14, dy: 0)
        precondition(show([orb]) == nil)
        precondition(show([voiceInput]) == voice)
        precondition(show([voiceInput, orb], hit: false) == nil)
        precondition(show([orb, voiceInput]) == voice)
        precondition(show([panel]) == standard)
        precondition(show([orb, panel], hit: false) == nil)
        precondition(show([panel, orb]) == standard)
    }

    private static func checkFieldTracking(panel: CGRect, screen: CGRect, outline: CGFloat) {
        // Same outer panel for the entire animation. Only the interactive
        // part of the window changes. AX may be absent throughout.
        let id = 91
        var tracker = SkydiveBar.Tracker()
        var now = 0.0
        func sample(_ host: CGRect, width: CGFloat?, moving: Bool = false,
                    number: Int = 91, on display: CGRect? = nil) -> CGRect {
            let visible = [display ?? screen]
            let input = SkydiveBar.resolve(in: [host], level: 104, moving: moving, windowNumber: number) { nil }!
            var calls = 0
            let bar = tracker.fit(input, at: now, moving: moving, primaryHeight: 982, visible: visible) { p in
                calls += 1
                precondition(p.y == 982 - host.minY - 58)
                guard let width else { return 0 }
                return abs(p.x - host.midX) <= width / 2 ? id : 0
            }
            precondition(calls <= 11)
            precondition(!tracker.shouldHide(bar, at: now))
            now += 1.0 / 120
            return bar.buttonFrame(primaryHeight: 982, visible: visible)!
        }

        let compact = sample(panel, width: 240)
        precondition(compact.minX == panel.midX + 126 + outline)
        precondition(tracker.poll(at: now, mouseDown: true) == .moving)
        precondition(sample(panel, width: 240, moving: true) == compact)
        precondition(sample(panel, width: nil) == compact)
        var last = compact
        for width in stride(from: CGFloat(240), through: 430, by: 0.5) {
            let frame = sample(panel, width: width)
            let gap = frame.minX - (panel.midX + width / 2 + outline)
            precondition((5...8).contains(gap))
            precondition(frame.minX >= last.minX && frame.midY == compact.midY)
            last = frame
        }
        precondition(last.minX == panel.midX + 221 + outline)
        for width in stride(from: CGFloat(430), through: 240, by: -0.5) {
            let frame = sample(panel, width: width)
            precondition(frame.minX <= last.minX && frame.midY == compact.midY)
            last = frame
        }
        precondition(last == compact)
        // A delayed hit test during motion must never replace a measured
        // 240 pt field with the 430 pt fallback, even on a long drag.
        for i in 1...120 {
            let dx = CGFloat(i), dy = CGFloat(i * 2)
            precondition(tracker.poll(at: now, mouseDown: true) == .moving)
            let frame = sample(panel.offsetBy(dx: dx, dy: dy), width: nil, moving: true)
            precondition(frame == compact.offsetBy(dx: dx, dy: -dy))
        }
        precondition(sample(panel, width: 240) == compact)
        let left = sample(panel, width: 240, on: CGRect(x: 100, y: 0, width: 800, height: 948))
        precondition(left.maxX == panel.midX - 126 - outline)
        // A different window cannot inherit the old offset. An ambiguous
        // hit (including a window opaque across the entire host) fails wide.
        precondition(sample(panel, width: 240, number: 99).minX == panel.midX + 221 + outline)
        precondition(sample(panel, width: 509).minX == panel.midX + 221 + outline)
        precondition(sample(panel, width: 240) == compact)
        precondition(sample(panel, width: nil) == compact)
        now += 0.20
        precondition(sample(panel, width: nil) == compact)
        now += 0.05
        precondition(sample(panel, width: nil).minX == panel.midX + 221 + outline)
        precondition(sample(panel, width: 240) == compact)
        // The host can extend off the left edge even when the field is
        // fully on screen. Its transparent margins must not set the gap.
        let offset = panel.offsetBy(dx: -617, dy: 0)
        precondition(sample(offset, width: nil, moving: true) == compact.offsetBy(dx: -617, dy: 0))
        precondition(sample(offset, width: 240).minX == 265.5 + outline)
    }

    private static func checkDrag(panel: CGRect, screen: CGRect, fps: Int) {
        var tracker = SkydiveBar.Tracker()
        let start = SkydiveBar.knownPanel(in: [panel], level: 104)!
        let original = start.buttonFrame(primaryHeight: 982, visible: [screen])!
        _ = tracker.shouldHide(start, at: 0)
        for frame in 1...fps {
            let time = Double(frame) / Double(fps)
            let held = frame <= fps * 9 / 10
            precondition(tracker.poll(at: time, mouseDown: held) == .moving)
            let dx = CGFloat(frame) * 3, dy = CGFloat(frame) * 2
            let moved = panel.offsetBy(dx: dx, dy: dy)
            let bar = SkydiveBar.resolve(in: [moved], level: 104, moving: true) { fatalError("drag queried AX") }!
            precondition(!tracker.shouldHide(bar, at: time))
            let current = bar.buttonFrame(primaryHeight: 982, visible: [screen])!
            precondition(current == original.offsetBy(dx: dx, dy: -dy))
        }
        precondition(tracker.poll(at: 1.2, mouseDown: false) == .normal)
    }
}
