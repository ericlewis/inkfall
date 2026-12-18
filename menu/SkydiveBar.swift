import AppKit
import ApplicationServices

// WindowServer and Accessibility use a top-left origin on the primary display.
// A wider transparent panel hosts either the input bar or the orb and its label.
struct SkydiveBar {
    private(set) var bounds: CGRect
    let level: Int
    private(set) var loading: Bool
    var isOrb = false
    // Track the host instead of the row. Expanding the field or changing
    // between a pill and an input must not count as dragging Skydive.
    private(set) var windowOrigin: CGPoint?
    private(set) var windowNumber: Int?
    var position: CGPoint { windowOrigin ?? CGPoint(x: bounds.midX, y: bounds.midY) }

    // The idle (240 pt) and typing (430 pt) rows share a 509 × 116 pt
    // transparent window. Its size alone cannot distinguish them.
    private static let compactWidth: CGFloat = 240
    private static let expandedWidth: CGFloat = 430

    static func locate(pid: pid_t, moving: Bool, windowNumber: Int?) -> SkydiveBar? {
        let windows: [NSDictionary]
        if moving, let windowNumber {
            // This Core Graphics API takes the IDs themselves as pointer-sized
            // array entries, with no retain/release callbacks.
            var entry = UnsafeRawPointer(bitPattern: windowNumber)
            guard let ids = CFArrayCreate(nil, &entry, 1, nil),
                  let rows = CGWindowListCreateDescriptionFromArray(ids) as? [NSDictionary] else { return nil }
            windows = rows.filter { $0[kCGWindowIsOnscreen] as? Bool == true }
        } else {
            guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                         kCGNullWindowID) as? [NSDictionary] else { return nil }
            windows = rows
        }
        let layer = Int(CGWindowLevelForKey(.overlayWindow)) + 2
        var inputWindow: Int?
        let panels = windows.compactMap { window -> CGRect? in
            guard window[kCGWindowOwnerPID] as? pid_t == pid,
                  window[kCGWindowLayer] as? Int == layer,
                  (window[kCGWindowAlpha] as? Double ?? 0) > 0,
                  let dict = window[kCGWindowBounds] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: dict) else { return nil }
            if frame.size == inputSize || isStatusPanel(frame) {
                inputWindow = window[kCGWindowNumber] as? Int
            }
            return frame
        }
        var result = resolve(in: panels, level: layer, moving: moving) {
            guard AXIsProcessTrusted() else { return nil }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.08)
            if let list = attribute(app, kAXWindowsAttribute) as? [AXUIElement] {
                // Avoid reading input values, button labels or drawn text.
                for window in list {
                    guard let frame = rect(window), matchesWindow(frame, in: panels) else { continue }
                    for group in children(window) {
                        for row in children(group) {
                            guard let bar = rect(row), frame.contains(bar), (28...48).contains(bar.height),
                                  bar.width >= 160 else { continue }
                            if let anchor = inputRow(bar, buttons: buttonFrames(row), level: layer) { return anchor }
                        }
                    }
                }
            }
            return nil
        }
        if result?.windowOrigin != nil { result?.windowNumber = inputWindow }
        return result
    }

    // WindowServer rounds positions to points while AX can return half-points.
    static func matchesWindow(_ frame: CGRect, in panels: [CGRect]) -> Bool {
        guard frame.height <= 140 || isStatusPanel(frame) else { return false }
        return panels.filter {
            abs($0.minX - frame.minX) <= 1 && abs($0.minY - frame.minY) <= 1 &&
            abs($0.width - frame.width) <= 1 && abs($0.height - frame.height) <= 1
        }.count == 1
    }

    // Both orb layouts share the same top inset. The taller panel adds a
    // second row underneath, and the task label can be as wide as the panel.
    private static func isStatusPanel(_ panel: CGRect) -> Bool {
        panel.width == 509 && (panel.height == 157 || panel.height == 191)
    }

    private static let inputSize = CGSize(width: 509, height: 116)

    static func resolve(in panels: [CGRect], level: Int, moving: Bool = false,
                        accessible: () -> SkydiveBar?) -> SkydiveBar? {
        let known = knownPanel(in: panels, level: level)
        // The orb needs no AX calls. While dragging, the window position is
        // fresher than the AX hierarchy, which can lag by several frames.
        if panels.contains(where: isStatusPanel) || (moving && known != nil) { return known }
        guard panels.contains(where: { $0.height <= 140 }) else { return nil }
        guard var measured = accessible() else { return known }
        measured.windowOrigin = known?.windowOrigin
        return measured
    }

    struct Tracker {
        private var previous: SkydiveBar?
        private var nextIdle: TimeInterval = 0
        private var nextSurvey: TimeInterval = 0
        private var fastUntil: TimeInterval = 0
        private var missingEdgeSince: TimeInterval?
        var windowNumber: Int? { previous?.windowNumber }

        enum Poll { case skip, normal, moving }

        mutating func poll(at time: TimeInterval, mouseDown: Bool) -> Poll {
            if time < fastUntil || (mouseDown && previous != nil) { return .moving }
            guard time >= nextIdle else { return .skip }
            if windowNumber != nil && time < nextSurvey { return .moving }
            nextSurvey = time + 0.25
            return .normal
        }

        // Keep a measured field attached to its host during translation. A
        // hit test against a moving window can observe a different frame
        // from the one WindowServer just reported.
        mutating func fit(_ bar: SkydiveBar, at time: TimeInterval, moving: Bool,
                          primaryHeight: CGFloat, visible: [CGRect],
                          windowAt: (CGPoint) -> Int) -> SkydiveBar {
            guard !bar.isOrb, let number = bar.windowNumber, let origin = bar.windowOrigin else { return bar }
            let prior = previous.flatMap { !$0.isOrb && $0.windowNumber == number ? $0 : nil }
            // Use the same coordinate source on survey and movement frames.
            // AX and WindowServer can differ by half a point at rest.
            let center = CGPoint(x: origin.x + inputSize.width / 2, y: primaryHeight - bar.bounds.midY)
            guard let screen = visible.first(where: { $0.contains(center) }) else { return bar }
            var result = bar
            if moving, let prior { result.loading = prior.loading }
            let translated = prior.map { $0.position != bar.position } ?? false
            let direction: CGFloat = center.x <= screen.midX ? 1 : -1
            if translated, let prior {
                missingEdgeSince = nil
                result.bounds = prior.bounds.offsetBy(dx: origin.x - prior.position.x, dy: origin.y - prior.position.y)
                return result
            }
            let width = SkydiveBar.fieldWidth { radius in
                windowAt(CGPoint(x: center.x + direction * radius, y: center.y)) == number
            }
            if let width {
                result.bounds.size.width = width
                missingEdgeSince = nil
            } else if let prior {
                let since = missingEdgeSince ?? time
                missingEdgeSince = since
                if time - since < 0.25 { result.bounds.size.width = prior.bounds.width }
            } else {
                missingEdgeSince = nil
            }
            result.bounds.origin.x = center.x - result.bounds.width / 2
            return result
        }

        // A moving panel can pause on a single frame or coast after mouse-up.
        // Keep tracking for a short tail. Retry a missing window for one frame.
        mutating func shouldHide(_ bar: SkydiveBar?, at time: TimeInterval) -> Bool {
            defer { previous = bar }
            guard let bar else {
                if previous != nil { fastUntil = time + 0.15; return false }
                fastUntil = 0
                nextIdle = time + 0.25
                return true
            }
            if let previous, previous.position != bar.position || previous.bounds.width != bar.bounds.width {
                fastUntil = time + 0.15
            }
            nextIdle = time + (bar.isOrb || bar.windowNumber == nil ? 0.12 : 1.0 / 30)
            return false
        }
    }

    // At the field's midline only the visible input accepts clicks. Test
    // the two resting sizes first, then bisect the edge during animation.
    // No clicks, pixels, window titles or field contents are involved.
    static func fieldWidth(contains: (CGFloat) -> Bool) -> CGFloat? {
        let compact = compactWidth / 2, expanded = expandedWidth / 2
        guard contains(compact - 2), !contains(expanded + 3) else { return nil }
        var low = compact + 1, high = expanded - 2
        if !contains(low) { return compactWidth }
        if contains(high) { return expandedWidth }
        while high - low > 1 {
            let middle = (low + high) / 2
            if contains(middle) { low = middle } else { high = middle }
        }
        return high.rounded() * 2
    }

    static func inputRow(_ row: CGRect, buttons: [CGRect], level: Int) -> SkydiveBar? {
        guard (28...48).contains(row.height), row.width >= 160 else { return nil }
        // When idle Skydive shrinks its stop button and overlays it on
        // the microphone. While working both are full size and side by side.
        let visible = buttons.filter {
            (18...32).contains($0.width) && abs($0.midY - row.midY) <= 3 && $0.midX > row.midX
        }
        guard let edge = visible.first(where: { abs($0.maxX - row.maxX) <= 12 }) else { return nil }
        return SkydiveBar(bounds: row, level: level, loading: visible.contains { $0.maxX <= edge.minX })
    }

    // The measured 68 pt orb group is centered on the window, independent
    // of the variable-width label and its trailing stop button.
    static func knownPanel(in panels: [CGRect], level: Int) -> SkydiveBar? {
        let matches = panels.filter { $0.size == inputSize || isStatusPanel($0) }
        guard matches.count == 1, let frame = matches.first else { return nil }
        if isStatusPanel(frame) {
            let orb = CGRect(x: frame.midX - 34, y: frame.minY + 26, width: 68, height: 68)
            return SkydiveBar(bounds: orb, level: level, loading: true, isOrb: true, windowOrigin: frame.origin)
        }
        // During motion, AX timeouts or missing permissions, reserve enough
        // room for the entire expanded field, including its trailing controls.
        let bar = CGRect(x: frame.midX - expandedWidth / 2, y: frame.midY - 18,
                         width: expandedWidth, height: 36)
        return SkydiveBar(bounds: bar, level: level, loading: false, windowOrigin: frame.origin)
    }

    func buttonFrame(primaryHeight: CGFloat, visible: [CGRect]) -> CGRect? {
        let y = primaryHeight - bounds.midY
        guard let screen = visible.first(where: { $0.contains(CGPoint(x: bounds.midX, y: y)) })
        else { return nil }
        let diameter = isOrb ? 28 : min(36, bounds.height)
        let gap: CGFloat = isOrb ? 2 : 6
        // Allow the button's center to slide down to the orb's centerline
        // under the menu bar. This still clears the entire pill by 7 pt.
        let bottom = isOrb ? min(y + 2, screen.maxY - diameter) : y - diameter / 2
        if isOrb && bottom + diameter / 2 < y { return nil }
        for x in [bounds.maxX + gap, bounds.minX - diameter - gap] {
            let candidate = CGRect(x: x, y: bottom, width: diameter, height: diameter)
            if screen.contains(candidate) { return candidate }
        }
        return nil
    }

    private static func attribute(_ item: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(item, name as CFString, &value) == .success ? value : nil
    }

    private static func children(_ item: AXUIElement) -> [AXUIElement] {
        attribute(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func buttonFrames(_ item: AXUIElement) -> [CGRect] {
        children(item).compactMap { child in
            guard attribute(child, kAXRoleAttribute) as? String == kAXButtonRole else { return nil }
            return rect(child)
        }
    }

    private static func rect(_ item: AXUIElement) -> CGRect? {
        var point = CGPoint.zero, size = CGSize.zero
        guard let p = attribute(item, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = attribute(item, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &point),
              AXValueGetValue(s as! AXValue, .cgSize, &size),
              point.x.isFinite, point.y.isFinite, size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: point, size: size)
    }
}
