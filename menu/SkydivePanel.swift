import SwiftUI

enum WaveformState: Equatable {
    case idle, waiting, speaking, muted
}

private struct WaveformButton: View {
    let state: WaveformState
    let diameter: CGFloat
    let openControls: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var color: Color {
        switch state {
        case .speaking: return Color(red: 1, green: 0.4, blue: 0.12)
        case .waiting: return Color(red: 0.42, green: 0.82, blue: 1)
        case .idle, .muted: return .white.opacity(hovered ? 1 : 0.8)
        }
    }

    var body: some View {
        Button(action: openControls) {
            ZStack {
                if #available(macOS 26.0, *) {
                    Circle().fill(.clear).glassEffect(.regular, in: .circle)
                } else {
                    Circle().fill(.regularMaterial)
                }
                Circle().fill(Color.white.opacity(hovered ? 0.14 : 0.04))
                Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.5)
                Image(systemName: state == .muted ? "speaker.slash" : "waveform")
                    .font(.system(size: diameter < 32 ? 14 : 16, weight: .medium))
                    .foregroundStyle(color)
                    .symbolEffect(.variableColor.iterative, options: .repeating,
                                  isActive: state == .speaking && !reduceMotion)
            }
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel("Open Inkfall controls")
        .help("Open Inkfall controls")
        .environment(\.colorScheme, .dark)
    }
}

private final class ButtonHost: NSHostingView<WaveformButton> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class SkydivePanel: NSPanel {
    private let openControls: () -> Void
    private let refresh: () -> Void
    private var link: CADisplayLink?
    private var state: WaveformState?
    private var lastFrame: CGRect?

    init(openControls: @escaping () -> Void, refresh: @escaping () -> Void) {
        self.openControls = openControls
        self.refresh = refresh
        super.init(contentRect: NSRect(x: 0, y: 0, width: 36, height: 36),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        backgroundColor = .clear
        isOpaque = false
        hidesOnDeactivate = false
        hasShadow = true
        isMovable = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    @objc private func refreshFrame(_ sender: CADisplayLink) { refresh() }

    override func orderOut(_ sender: Any?) {
        link?.invalidate()
        link = nil
        super.orderOut(sender)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) {
            openControls()
        } else {
            super.sendEvent(event)
        }
    }

    func present(_ bar: SkydiveBar, at target: CGRect, state: WaveformState) {
        if self.state != state || lastFrame?.size != target.size {
            self.state = state
            let button = WaveformButton(state: state, diameter: target.width, openControls: openControls)
            if let host = contentView as? ButtonHost {
                host.rootView = button
            } else {
                contentView = ButtonHost(rootView: button)
            }
        }
        if level.rawValue != bar.level + 1 { level = .init(rawValue: bar.level + 1) }
        if lastFrame != target || !isVisible {
            if lastFrame?.size == target.size && isVisible {
                setFrameOrigin(target.origin)
            } else {
                setFrame(target, display: true, animate: false)
            }
            lastFrame = target
        }
        if !isVisible { orderFrontRegardless() }
        if link == nil {
            let link = displayLink(target: self, selector: #selector(refreshFrame(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }
}
