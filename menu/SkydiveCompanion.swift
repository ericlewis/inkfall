import Combine
import SwiftUI

@MainActor
final class SkydiveCompanion: NSObject, ObservableObject, NSPopoverDelegate {
    @Published var enabled = UserDefaults.standard.bool(forKey: "showBesideSkydive") {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "showBesideSkydive")
            track(model.pids)
        }
    }

    private let model: MenuModel
    private var observer: AnyCancellable?
    private var timer: Timer?
    private var pid: pid_t?
    private var panel: SkydivePanel?
    private var popover: NSPopover?
    private var restingPosition: CGPoint?
    private var generation = 0
    private var sampling = false
    private var tracker = SkydiveBar.Tracker()
    private let worker = DispatchQueue(label: "inkfall.bar.position", qos: .userInitiated)

    init(model: MenuModel) {
        self.model = model
        super.init()
        observer = model.$pids.removeDuplicates().sink { [weak self] in self?.track($0) }
    }

    private func track(_ pids: [pid_t]) {
        timer?.invalidate()
        timer = nil
        generation += 1
        sampling = false
        tracker = SkydiveBar.Tracker()
        pid = nil
        hide()
        // Don't guess which instance to follow when multiple copies are open.
        guard enabled, pids.count == 1 else { return }
        pid = pids[0]
        // A hidden or off-screen window gets no display callbacks. Keep a
        // slow discovery timer independent of the on-screen tracking cadence.
        let tick = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        tick.tolerance = 0.02
        tick.fireDate = Date(timeIntervalSinceNow: 0.3)
        RunLoop.main.add(tick, forMode: .common)
        timer = tick
        update()
    }

    private func update() {
        guard let pid, !sampling else { return }
        let pressed = NSEvent.pressedMouseButtons & 1 != 0
        let poll = tracker.poll(at: ProcessInfo.processInfo.systemUptime, mouseDown: pressed)
        guard poll != .skip else { return }
        let windowNumber = tracker.windowNumber
        sampling = true
        worker.async { [weak self, generation] in
            let sample = autoreleasepool {
                SkydiveBar.locate(pid: pid, moving: poll == .moving, windowNumber: windowNumber)
            }
            DispatchQueue.main.async {
                guard let self, self.generation == generation else { return }
                self.sampling = false
                let time = ProcessInfo.processInfo.systemUptime
                let screens = NSScreen.screens
                guard let height = screens.first?.frame.height else { self.hide(); return }
                let visible = screens.map(\.visibleFrame)
                let below = self.panel.flatMap { $0.isVisible ? $0.windowNumber : nil } ?? 0
                let bar = sample.map { raw in
                    self.tracker.fit(raw, at: time, moving: poll == .moving,
                                     primaryHeight: height, visible: visible) { point in
                        NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: below)
                    }
                }
                let hide = self.tracker.shouldHide(bar, at: time)
                if let bar {
                    self.show(bar, mouseDown: pressed || NSEvent.pressedMouseButtons & 1 != 0,
                              height: height, visible: visible)
                } else if hide { self.hide() }
            }
        }
    }

    private func show(_ bar: SkydiveBar, mouseDown: Bool, height: CGFloat, visible: [CGRect]) {
        // Dismiss before the panel moves. Never drag an attached popover
        // through a screen edge, or dismiss it just for pressing the mouse.
        if mouseDown, let restingPosition {
            if bar.position != restingPosition, let popover {
                popover.animates = false
                popover.close()
            }
        } else {
            restingPosition = bar.position
        }
        guard let frame = bar.buttonFrame(primaryHeight: height, visible: visible)
        else { hide(); return }
        let panel = self.panel ?? SkydivePanel(openControls: { [weak self] in self?.settings() },
                                               refresh: { [weak self] in self?.update() })
        self.panel = panel
        let state: WaveformState = model.muted ? .muted : model.speaking ? .speaking :
            bar.loading ? .waiting : .idle
        panel.present(bar, at: frame, state: state)
    }

    private func settings() {
        guard let view = panel?.contentView, popover?.isShown != true else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        let content = NSHostingController(rootView: InkfallMenu(model: model, companion: self))
        content.sizingOptions = [.preferredContentSize]
        popover.contentViewController = content
        self.popover = popover
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
        if let panel { content.view.window?.level = .init(rawValue: panel.level.rawValue + 1) }
    }

    func popoverDidClose(_ notification: Notification) {
        if notification.object as? NSPopover === popover { popover = nil }
    }

    private func hide() {
        restingPosition = nil
        popover?.close()
        if panel?.isVisible == true { panel?.orderOut(nil) }
    }
}
