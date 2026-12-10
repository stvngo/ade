import AppKit
import SwiftUI

/// Behind-window blur (the "tiny bit of transparency").
struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .underWindowBackground
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blending
        v.state = .active
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = material
        v.blendingMode = blending
    }
}

/// A small rotating arc used for "working" / "creating" states.
struct Spinner: View {
    var color: Color = .accentColor
    var size: CGFloat = 12
    var lineWidth: CGFloat = 1.6
    var period: Double = 0.9

    // The angle is derived from the clock on every frame instead of a `repeatForever` implicit
    // animation. A repeating implicit animation also captures any layout change that happens in
    // the same transaction (e.g. Home fading in), making the spinner drift around forever.
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let angle = t.truncatingRemainder(dividingBy: period) / period * 360
            ZStack {
                Circle().stroke(color.opacity(0.22), lineWidth: lineWidth)
                Circle()
                    .trim(from: 0, to: 0.3)
                    .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(angle))
            }
            .frame(width: size, height: size)
        }
        .frame(width: size, height: size)
    }
}

/// The status glyph shown next to a session.
struct StatusIcon: View {
    var status: SessionStatus
    var size: CGFloat = 13

    var body: some View {
        switch status {
        case .starting:
            Spinner(color: Theme.blue, size: size)
        case .working:
            Spinner(color: Theme.blue, size: size)
        case .finished:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: size))
                .foregroundStyle(Theme.green)
        case .needsInput:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: size))
                .foregroundStyle(Theme.orange)
        case .exited:
            Image(systemName: "stop.circle")
                .font(.system(size: size))
                .foregroundStyle(.secondary)
        case .idle:
            Circle()
                .stroke(Color.secondary.opacity(0.5), lineWidth: 1.2)
                .frame(width: size - 2, height: size - 2)
                .frame(width: size, height: size)
        }
    }
}

enum Theme {
    static let blue = Color(red: 0.40, green: 0.62, blue: 1.0)
    static let green = Color(red: 0.36, green: 0.80, blue: 0.47)
    static let orange = Color(red: 0.98, green: 0.66, blue: 0.30)
    static let red = Color(red: 0.95, green: 0.38, blue: 0.40)
    static let violet = Color(red: 0.62, green: 0.55, blue: 0.98)
    static let windowTint = Color(red: 0.115, green: 0.125, blue: 0.15)
    static let panel = Color(red: 0.17, green: 0.18, blue: 0.21)
    static let hairline = Color.white.opacity(0.07)

    static func statusColor(_ s: SessionStatus) -> Color {
        switch s {
        case .working, .starting: return blue
        case .finished: return green
        case .needsInput: return orange
        case .exited: return red.opacity(0.8)
        case .idle: return .secondary
        }
    }
}

/// Keyboard key hint, e.g. ⌘J.
struct KeyHint: View {
    var keys: String
    var label: String? = nil
    var body: some View {
        HStack(spacing: 4) {
            Text(keys)
                .font(.system(size: 10, weight: .medium))
                .padding(.horizontal, 4).padding(.vertical, 1.5)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.08)))
            if let label { Text(label).font(.system(size: 11)) }
        }
        .foregroundStyle(.secondary)
    }
}

/// A translucent floating card used by the overlays (to-dos, project search…).
struct FloatingPanel<Content: View>: View {
    var width: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(width: width)
            .background(
                ZStack {
                    VisualEffectView(material: .hudWindow, blending: .withinWindow)
                    Theme.panel.opacity(0.72)
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.09)))
            .shadow(color: .black.opacity(0.45), radius: 40, y: 18)
    }
}

/// Hover-tracking helper.
struct HoverButtonStyle: ButtonStyle {
    var padding: CGFloat = 4
    func makeBody(configuration: Configuration) -> some View {
        HoverBody(configuration: configuration, padding: padding)
    }
    private struct HoverBody: View {
        let configuration: Configuration
        let padding: CGFloat
        @State private var hover = false
        var body: some View {
            configuration.label
                .padding(padding)
                .background(RoundedRectangle(cornerRadius: 5)
                    .fill(Color.white.opacity(configuration.isPressed ? 0.14 : hover ? 0.08 : 0)))
                .contentShape(Rectangle())
                .onHover { hover = $0 }
        }
    }
}

/// ↑/↓ handling for lists driven from a focused text field. A local event monitor is used
/// because the field editor consumes arrow keys before `.onKeyPress` sees them.
private final class ArrowKeyMonitor {
    var monitor: Any?
    var up: () -> Void = {}
    var down: () -> Void = {}

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
            switch event.keyCode {
            case 125: self.down(); return nil
            case 126: self.up(); return nil
            default: return event
            }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    deinit { stop() }
}

private struct ArrowKeysModifier: ViewModifier {
    var up: () -> Void
    var down: () -> Void
    @State private var monitor = ArrowKeyMonitor()

    func body(content: Content) -> some View {
        content
            .onAppear {
                monitor.up = up
                monitor.down = down
                monitor.start()
            }
            .onDisappear { monitor.stop() }
    }
}

extension View {
    /// Calls `up` / `down` for the arrow keys while this view is on screen.
    func arrowKeys(up: @escaping () -> Void, down: @escaping () -> Void) -> some View {
        modifier(ArrowKeysModifier(up: up, down: down))
    }
}
