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
        precondition(!SkydiveBar.matchesWindow(setup, in: [setup, listening]))
        precondition(!SkydiveBar.matchesWindow(canvas, in: [canvas, panel]))
        for orb in [listening, thinking] {
            let anchor = SkydiveBar.resolve(in: [orb, setup, canvas], level: 104) { fatalError("orb queried AX") }!
            precondition(anchor.loading && anchor.isOrb)
            let button = anchor.buttonFrame(primaryHeight: 982, visible: [visible])!
            precondition(button == CGRect(x: 792.5, y: 918, width: 28, height: 28))
            // Cover both measured 83/88 pt pills, every width through the
            // old 160 pt cutoff, and long labels like "Smooth waveform following".
            for width in stride(from: CGFloat(60), through: orb.width, by: 0.5) {
                checkClearance(button, panel: orb, width: width)
            }
            precondition(SkydiveBar.matchesWindow(orb.offsetBy(dx: 0.5, dy: 0), in: [orb, setup]))
            precondition(!SkydiveBar.matchesWindow(orb, in: [orb, orb]))
        }
        for rate in [60, 120] { checkDrag(panel: listening, screen: visible, fps: rate) }
        let rightEdge = listening.offsetBy(dx: 715, dy: 0)
        let right = SkydiveBar.knownPanel(in: [rightEdge], level: 104)!
        let left = right.buttonFrame(primaryHeight: 982, visible: [visible])!
        precondition(left.maxX < right.bounds.minX)
        checkClearance(left, panel: rightEdge, width: 160)
        let top = SkydiveBar.knownPanel(in: [thinking.offsetBy(dx: 0, dy: -10)], level: 104)!
        let limited = top.buttonFrame(primaryHeight: 982, visible: [visible])!
        precondition(limited.maxY == visible.maxY)
        checkClearance(limited, panel: thinking.offsetBy(dx: 0, dy: -10), width: 183)
        let tight = SkydiveBar.knownPanel(in: [thinking.offsetBy(dx: 0, dy: -28)], level: 104)!
        precondition(tight.buttonFrame(primaryHeight: 982, visible: [visible]) == nil)
        precondition(SkydiveBar.resolve(in: [listening, panel], level: 104) { fatalError("ambiguous") } == nil)
        precondition(SkydiveBar.knownPanel(in: [listening, thinking], level: 104) == nil)
        precondition(SkydiveBar.knownPanel(in: [listening.insetBy(dx: 0, dy: 1)], level: 104) == nil)
        precondition(SkydiveBar.knownPanel(in: [], level: 104) == nil)
        precondition(SkydiveBar.knownPanel(in: [panel, panel], level: 104) == nil)
        let mic = CGRect(x: 846.5, y: 52, width: 24, height: 24)
        let small = mic.insetBy(dx: 8, dy: 8)
        let idle = SkydiveBar.inputRow(row, buttons: [small, mic], level: 104)!
        let busy = SkydiveBar.inputRow(row, buttons: [mic.offsetBy(dx: -30, dy: 0), mic], level: 104)!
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
        for layout in [panel, listening, thinking, panel] {
            let next = SkydiveBar.knownPanel(in: [layout], level: 104)!
            precondition(!tracker.shouldHide(next, at: 1))
            precondition(tracker.poll(at: 1.01, mouseDown: true) == .moving)
            precondition(!tracker.shouldHide(nil, at: 1.02))
            precondition(tracker.poll(at: 1.03, mouseDown: false) == .moving)
        }
        precondition(tracker.shouldHide(nil, at: 1.04))
        precondition(SkydiveBar.inputRow(row, buttons: [small], level: 104) == nil)
        let rect = CGRect(x: 882.5, y: 900, width: 36, height: 36)
        for bar in [idle, busy] {
            precondition(bar.buttonFrame(primaryHeight: 982, visible: [visible]) == rect)
        }
        let compact = SkydiveBar.resolve(in: [panel], level: 104) { idle }!
        precondition(compact.position == fallback.position)
        precondition(compact.position == SkydiveBar.knownPanel(in: [listening], level: 104)?.position)
        checkInput(panel: panel, visible: visible, fallback: fallback)
        checkFieldTracking(panel: panel, screen: visible)
        // The secondary display is left of the primary and 100 points higher.
        let other = visible.offsetBy(dx: -1512, dy: 100)
        let moved = SkydiveBar(bounds: row.offsetBy(dx: -1512, dy: -100), level: 104, loading: false)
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

    private static func checkFieldTracking(panel: CGRect, screen: CGRect) {
        // Same outer panel for the entire animation. Only the interactive
        // part of the window changes. AX may be absent throughout.
        let id = 91
        var tracker = SkydiveBar.Tracker()
        var now = 0.0
        func sample(_ host: CGRect, width: CGFloat?, moving: Bool = false,
                    number: Int = 91, on display: CGRect? = nil) -> CGRect {
            let visible = [display ?? screen]
            let raw = SkydiveBar.knownPanel(in: [host], level: 104)!
            let input = SkydiveBar(bounds: raw.bounds, level: 104, loading: false,
                                   windowOrigin: host.origin, windowNumber: number)
            var calls = 0
            let bar = tracker.fit(input, at: now, moving: moving, primaryHeight: 982, visible: visible) { p in
                calls += 1
                precondition(p.y == 982 - host.midY)
                guard let width else { return 0 }
                return abs(p.x - host.midX) <= width / 2 ? id : 0
            }
            precondition(calls <= 11)
            precondition(!tracker.shouldHide(bar, at: now))
            now += 1.0 / 120
            return bar.buttonFrame(primaryHeight: 982, visible: visible)!
        }

        let compact = sample(panel, width: 240)
        precondition(compact.minX == panel.midX + 126)
        precondition(tracker.poll(at: now, mouseDown: true) == .moving)
        precondition(sample(panel, width: 240, moving: true) == compact)
        precondition(sample(panel, width: nil) == compact)
        var last = compact
        for width in stride(from: CGFloat(240), through: 430, by: 0.5) {
            let frame = sample(panel, width: width)
            let gap = frame.minX - (panel.midX + width / 2)
            precondition((5...8).contains(gap))
            precondition(frame.minX >= last.minX && frame.midY == compact.midY)
            last = frame
        }
        precondition(last.minX == panel.midX + 221)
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
        precondition(left.maxX == panel.midX - 126)
        // A different window cannot inherit the old offset. An ambiguous
        // hit (including a window opaque across the entire host) fails wide.
        precondition(sample(panel, width: 240, number: 99).minX == panel.midX + 221)
        precondition(sample(panel, width: 509).minX == panel.midX + 221)
        precondition(sample(panel, width: 240) == compact)
        precondition(sample(panel, width: nil) == compact)
        now += 0.20
        precondition(sample(panel, width: nil) == compact)
        now += 0.05
        precondition(sample(panel, width: nil).minX == panel.midX + 221)
        precondition(sample(panel, width: 240) == compact)
        // The host can extend off the left edge even when the field is
        // fully on screen. Its transparent margins must not set the gap.
        let offset = panel.offsetBy(dx: -617, dy: 0)
        precondition(sample(offset, width: nil, moving: true) == compact.offsetBy(dx: -617, dy: 0))
        precondition(sample(offset, width: 240).minX == 265.5)
    }

    private static func checkClearance(_ button: CGRect, panel: CGRect, width: CGFloat) {
        let pill = CGRect(x: panel.midX - width / 2, y: 982 - panel.minY - 109, width: width, height: 28)
        let stop = CGRect(x: pill.maxX - 26, y: pill.minY + 2, width: 24, height: 24)
        precondition(!button.intersects(stop.insetBy(dx: -6, dy: -6)))
        precondition(button.minY >= pill.maxY + 6)
    }

    private static func checkDrag(panel: CGRect, screen: CGRect, fps: Int) {
        var tracker = SkydiveBar.Tracker()
        let start = SkydiveBar.knownPanel(in: [panel], level: 104)!
        let original = start.buttonFrame(primaryHeight: 982, visible: [screen])!
        _ = tracker.shouldHide(start, at: 0)
        var last = original
        for frame in 1...fps {
            let time = Double(frame) / Double(fps)
            let held = frame <= fps * 9 / 10
            precondition(tracker.poll(at: time, mouseDown: held) == .moving)
            let dx = CGFloat(frame) * 3, dy = CGFloat(frame) * 2
            var moved = panel.offsetBy(dx: dx, dy: dy)
            if frame.isMultiple(of: 2) { moved.size.height = 191 }
            let bar = SkydiveBar.resolve(in: [moved], level: 104, moving: true) { fatalError("drag queried AX") }!
            precondition(!tracker.shouldHide(bar, at: time))
            let current = bar.buttonFrame(primaryHeight: 982, visible: [screen])!
            precondition(current == original.offsetBy(dx: dx, dy: -dy))
            for width: CGFloat in [83, 88, 160, 188, 320] {
                checkClearance(current, panel: moved, width: width)
                checkClearance(last, panel: moved, width: width)
            }
            last = current
        }
        precondition(tracker.poll(at: 1.2, mouseDown: false) == .normal)
    }
}
