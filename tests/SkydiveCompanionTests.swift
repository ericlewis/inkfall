// Exercise the real companion's click callback without opening windows, reading
// preferences, querying Accessibility or touching the playback service.
import Foundation
import Combine

struct UserDefaults {
    static let standard = Self()
    func bool(forKey: String) -> Bool { true }
    func set(_ value: Bool, forKey: String) { fatalError("preference write") }
}

@MainActor final class MenuModel {
    @Published var pids: [pid_t] = [91]
    var muted = false
    var speaking = false
    var ready = true
    let preview = Preview()
    final class Preview { var activeID: String? }
    func stopSpeaking() { fatalError("waveform stopped speech") }
}
struct InkfallMenu { let model: MenuModel; let companion: SkydiveCompanion }
enum WaveformState: Equatable { case idle, speaking, waiting, muted }
struct SkydiveBar {
    static var loadingNow = false
    static var hasInput = true
    static var onScreen = true
    static var origin = CGPoint(x: 120, y: 25)
    static var width: CGFloat = 240
    let position = origin
    static var hold: DispatchSemaphore?
    static var started = DispatchSemaphore(value: 0)
    let loading: Bool
    let moving: Bool
    static func locate(pid: pid_t, moving: Bool, windowNumber: Int?) -> Self? {
        if let hold {
            started.signal()
            precondition(hold.wait(timeout: .now() + 2) == .success)
        }
        return hasInput ? Self(loading: loadingNow, moving: moving) : nil
    }
    let bounds = CGRect(x: origin.x, y: origin.y, width: width, height: 36)
    func buttonFrame(primaryHeight: CGFloat, visible: [CGRect]) -> CGRect? { Self.onScreen ? bounds : nil }
    struct Tracker {
        var windowNumber: Int? { nil }
        func fit(_ bar: SkydiveBar, at: TimeInterval, moving: Bool, primaryHeight: CGFloat,
                 visible: [CGRect], windowAt: (CGPoint) -> Int) -> SkydiveBar { bar }
        enum Poll { case skip, moving, normal }
        func poll(at time: TimeInterval, mouseDown: Bool) -> Poll { mouseDown ? .moving : .normal }
        func shouldHide(_ bar: SkydiveBar?, at time: TimeInterval) -> Bool { bar == nil }
    }
}
struct NSScreen {
    let frame = CGRect(x: 0, y: 0, width: 1400, height: 850)
    var visibleFrame: CGRect { frame }
    static let screens = [Self()]
}
struct NSEvent { static var pressedMouseButtons = 0 }
struct Level { let rawValue: Int }
final class MockWindow { var level = Level(rawValue: 105) }
final class MockView { let bounds = CGRect.zero; var window: MockWindow? }
final class NSHostingController {
    init(rootView: InkfallMenu) {}
    let view = MockView()
    enum Option { case preferredContentSize }
    var sizingOptions: [Option] = []
}
@MainActor protocol NSPopoverDelegate: AnyObject { func popoverDidClose(_ n: Notification) }
@MainActor final class NSPopover {
    static var visible: NSPopover?
    var animates = true
    enum Behavior { case transient }
    enum Edge { case minY }
    var behavior: Behavior = .transient
    weak var delegate: NSPopoverDelegate?
    var contentViewController: NSHostingController?
    var isShown: Bool { Self.visible === self }
    func show(relativeTo: CGRect, of: MockView, preferredEdge: Edge) { Self.visible = self }
    func close() {
        Self.visible = nil
        delegate?.popoverDidClose(Notification(name: Notification.Name("fixture"), object: self))
    }
}
@MainActor final class SkydivePanel {
    static weak var latest: SkydivePanel?
    let windowNumber = 12
    let openControls: () -> Void
    let refresh: () -> Void
    let contentView: MockView? = MockView()
    let level = Level(rawValue: 104)
    var isVisible = false
    var displayed: WaveformState?
    var moving = false
    var updates = 0
    var openWhenPresented = false
    init(openControls: @escaping () -> Void, refresh: @escaping () -> Void) {
        self.openControls = openControls
        self.refresh = refresh
        Self.latest = self
    }
    func present(_ bar: SkydiveBar, at: CGRect, state: WaveformState) {
        openWhenPresented = NSPopover.visible != nil
        displayed = state
        moving = bar.moving
        updates += 1
        isVisible = true
    }
    func orderOut(_ sender: Any?) { isVisible = false }
}

@main @MainActor
enum SkydiveCompanionTests {
    static func main() async {
        for state in ["idle", "thinking", "speaking", "muted", "preview", "disconnected"] {
            let model = MenuModel()
            SkydiveBar.loadingNow = state == "thinking"
            model.speaking = state == "speaking"
            model.muted = state == "muted"
            model.ready = state != "disconnected"
            model.preview.activeID = state == "preview" ? "sample" : nil
            let companion = SkydiveCompanion(model: model)
            for _ in 0..<200 where SkydivePanel.latest?.isVisible != true {
                try? await Task.sleep(for: .milliseconds(5))
            }
            guard let button = SkydivePanel.latest, button.isVisible else { fatalError("button absent") }
            if state == "thinking" { precondition(button.displayed == .waiting) }
            if state == "speaking" { precondition(button.displayed == .speaking) }
            button.openControls()
            guard let popover = NSPopover.visible else { fatalError("missing controls") }
            button.openControls()
            precondition(NSPopover.visible === popover)
            precondition(model.muted == (state == "muted"))
            precondition(model.speaking == (state == "speaking"))
            precondition((model.preview.activeID != nil) == (state == "preview"))
            if state == "speaking" {
                // Collapsing to the orb dismisses the controls only. When
                // the field comes back the button still reflects playback.
                SkydiveBar.hasInput = false
                button.refresh()
                for _ in 0..<200 where button.isVisible {
                    try? await Task.sleep(for: .milliseconds(2))
                }
                precondition(!button.isVisible && NSPopover.visible == nil)
                precondition(model.speaking && !model.muted)
                SkydiveBar.hasInput = true
                let next = button.updates + 1
                button.refresh()
                await untilPresented(button, count: next)
                precondition(button.isVisible && button.displayed == .speaking)
                precondition(NSPopover.visible == nil)
            }
            if state == "idle" {
                // Simulate a slow WindowServer read. Refreshes must coalesce,
                // not enqueue an obsolete window position for every frame.
                let release = DispatchSemaphore(value: 0)
                SkydiveBar.hold = release
                NSEvent.pressedMouseButtons = 1
                let updates = button.updates
                button.refresh()
                precondition(SkydiveBar.started.wait(timeout: .now() + 1) == .success)
                for _ in 0..<120 { button.refresh() }
                release.signal()
                for _ in 0..<200 where button.updates == updates {
                    try? await Task.sleep(for: .milliseconds(2))
                }
                precondition(button.updates == updates + 1 && button.moving)
                precondition(NSPopover.visible === popover)
                SkydiveBar.hold = nil
                // Typing into a stationary panel must not close its controls.
                SkydiveBar.width = 430
                button.refresh()
                await untilPresented(button, count: updates + 2)
                precondition(button.openWhenPresented && NSPopover.visible === popover)
                SkydiveBar.origin.x += 2
                button.refresh()
                await untilPresented(button, count: updates + 3)
                precondition(!button.openWhenPresented && !popover.animates && NSPopover.visible == nil)
                precondition(button.isVisible)
                NSEvent.pressedMouseButtons = 0
                button.openControls()
                precondition(NSPopover.visible != nil)
                SkydiveBar.origin.y += 30
                button.refresh()
                await untilPresented(button, count: updates + 4)
                precondition(button.openWhenPresented && NSPopover.visible != nil)
                // No available side on this screen: hide both surfaces.
                SkydiveBar.onScreen = false
                button.refresh()
                for _ in 0..<200 where button.isVisible {
                    try? await Task.sleep(for: .milliseconds(2))
                }
                precondition(!button.isVisible && NSPopover.visible == nil)
                SkydiveBar.onScreen = true
            }
            model.pids = []
            precondition(!button.isVisible && NSPopover.visible == nil)
            withExtendedLifetime(companion) {}
            print("PASS: \(state) tap opens controls, second tap keeps controls open, no audio action")
        }
    }

    private static func untilPresented(_ panel: SkydivePanel, count: Int) async {
        for _ in 0..<200 where panel.updates < count {
            try? await Task.sleep(for: .milliseconds(2))
        }
        precondition(panel.updates >= count)
    }
}
