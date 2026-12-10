import AppKit
import SwiftUI

// MARK: - Model

enum AnnotationTool: String, CaseIterable, Identifiable {
    case pen, highlighter, arrow, rectangle, ellipse
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .arrow: return "arrow.up.right"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        }
    }

    var label: String {
        switch self {
        case .pen: return "Pen"
        case .highlighter: return "Highlighter"
        case .arrow: return "Arrow"
        case .rectangle: return "Box"
        case .ellipse: return "Circle"
        }
    }

    /// Freehand tools keep every point; shape tools only use the first and last.
    var isFreehand: Bool { self == .pen || self == .highlighter }
}

struct AnnotationColor: Hashable {
    var r: CGFloat, g: CGFloat, b: CGFloat

    var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }
    var color: Color { Color(.sRGB, red: r, green: g, blue: b) }

    static let presets: [AnnotationColor] = [
        AnnotationColor(r: 1.00, g: 0.23, b: 0.19),  // red
        AnnotationColor(r: 1.00, g: 0.62, b: 0.04),  // orange
        AnnotationColor(r: 1.00, g: 0.84, b: 0.04),  // yellow
        AnnotationColor(r: 0.20, g: 0.84, b: 0.29),  // green
        AnnotationColor(r: 0.04, g: 0.52, b: 1.00),  // blue
        AnnotationColor(r: 0.75, g: 0.35, b: 0.95),  // purple
        AnnotationColor(r: 1.00, g: 1.00, b: 1.00),  // white
        AnnotationColor(r: 0.00, g: 0.00, b: 0.00),  // black
    ]
}

/// One mark on an image. Points are normalised to 0…1 of the image, and the width is a fraction
/// of the image width, so marks stay attached when the view zooms or resizes.
struct AnnotationStroke: Identifiable, Hashable {
    var id = UUID()
    var tool: AnnotationTool
    var color: AnnotationColor
    var width: CGFloat
    var points: [CGPoint]
}

// MARK: - Rendering (shared by the live overlay and the exported PNG)

enum AnnotationRenderer {
    /// Draws strokes into a context whose origin is top-left with y pointing down.
    static func draw(_ strokes: [AnnotationStroke], in ctx: CGContext, size: CGSize) {
        for s in strokes {
            let pts = s.points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
            guard let first = pts.first, let last = pts.last else { continue }
            let lineWidth = max(1, s.width * size.width) * (s.tool == .highlighter ? 3.5 : 1)
            ctx.saveGState()
            ctx.setStrokeColor(s.color.cgColor.copy(alpha: s.tool == .highlighter ? 0.38 : 1) ?? s.color.cgColor)
            ctx.setFillColor(s.color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(s.tool == .highlighter ? .butt : .round)
            ctx.setLineJoin(.round)
            switch s.tool {
            case .pen, .highlighter:
                if pts.count == 1 {
                    let r = lineWidth / 2
                    ctx.fillEllipse(in: CGRect(x: first.x - r, y: first.y - r, width: r * 2, height: r * 2))
                } else {
                    ctx.addLines(between: pts)
                    ctx.strokePath()
                }
            case .arrow:
                ctx.move(to: first)
                ctx.addLine(to: last)
                let angle = atan2(last.y - first.y, last.x - first.x)
                let head = max(lineWidth * 4.5, size.width * 0.018)
                for side: CGFloat in [-1, 1] {
                    let a = angle + .pi - side * .pi / 7
                    ctx.move(to: last)
                    ctx.addLine(to: CGPoint(x: last.x + head * cos(a), y: last.y + head * sin(a)))
                }
                ctx.strokePath()
            case .rectangle:
                ctx.stroke(rect(first, last))
            case .ellipse:
                ctx.strokeEllipse(in: rect(first, last))
            }
            ctx.restoreGState()
        }
    }

    private static func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// The image with its annotations burned in, at full pixel resolution, as PNG data.
    static func renderPNG(_ image: NSImage, strokes: [AnnotationStroke]) -> Data? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = cg.width, h = cg.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        // Flip to a top-left origin for the strokes.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        draw(strokes, in: ctx, size: CGSize(width: w, height: h))
        guard let out = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: out).representation(using: .png, properties: [:])
    }
}

// MARK: - Live drawing overlay

/// Sits exactly on top of the displayed image. Draws committed strokes plus the one in progress,
/// and (when active) turns drags into strokes.
struct AnnotationCanvas: View {
    var strokes: [AnnotationStroke]
    var active: Bool
    var tool: AnnotationTool
    var color: AnnotationColor
    var width: CGFloat
    var onCommit: (AnnotationStroke) -> Void

    @State private var current: AnnotationStroke?
    @State private var cursorPushed = false

    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                let all = strokes + (current.map { [$0] } ?? [])
                context.withCGContext { cg in AnnotationRenderer.draw(all, in: cg, size: size) }
            }
            .contentShape(Rectangle())
            .gesture(active ? drawGesture(size: geo.size) : nil)
            .onHover { inside in
                if inside && active && !cursorPushed { NSCursor.crosshair.push(); cursorPushed = true }
                if !inside && cursorPushed { NSCursor.pop(); cursorPushed = false }
            }
            .onChange(of: active) { _, isActive in
                if !isActive && cursorPushed { NSCursor.pop(); cursorPushed = false }
            }
            .onDisappear { if cursorPushed { NSCursor.pop(); cursorPushed = false } }
        }
        // Hit-testing stays on so hover can balance the cursor; the gesture only exists while active.
    }

    private func drawGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                let p = normalize(value.location, size)
                if current == nil {
                    current = AnnotationStroke(tool: tool, color: color, width: width,
                                               points: [normalize(value.startLocation, size)])
                }
                guard var stroke = current else { return }
                if tool.isFreehand {
                    // Skip points closer than ~1.5pt to keep paths light.
                    if let lastPoint = stroke.points.last,
                       hypot((lastPoint.x - p.x) * size.width, (lastPoint.y - p.y) * size.height) < 1.5 { return }
                    stroke.points.append(p)
                } else {
                    stroke.points = [stroke.points[0], p]
                }
                current = stroke
            }
            .onEnded { _ in
                if let stroke = current { onCommit(stroke) }
                current = nil
            }
    }

    private func normalize(_ p: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: min(1, max(0, p.x / max(size.width, 1))), y: min(1, max(0, p.y / max(size.height, 1))))
    }
}

// MARK: - Toolbar & send bar

struct AnnotationToolbar: View {
    @Binding var tool: AnnotationTool
    @Binding var color: AnnotationColor
    @Binding var width: CGFloat
    var canUndo: Bool
    var onUndo: () -> Void
    var onClear: () -> Void
    var onDone: () -> Void

    static let widths: [(CGFloat, String)] = [(0.003, "Thin"), (0.006, "Medium"), (0.012, "Thick")]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AnnotationTool.allCases) { t in
                Button { tool = t } label: {
                    Image(systemName: t.symbol)
                        .frame(width: 18, height: 16)
                        .foregroundStyle(tool == t ? Theme.violet : .white.opacity(0.85))
                }
                .help(t.label)
            }
            divider
            ForEach(AnnotationColor.presets, id: \.self) { c in
                Button { color = c } label: {
                    Circle().fill(c.color)
                        .frame(width: 12, height: 12)
                        .overlay(Circle().stroke(Color.white.opacity(color == c ? 0.95 : 0.2), lineWidth: color == c ? 2 : 1))
                        .padding(2)
                }
            }
            divider
            ForEach(Self.widths, id: \.0) { w, name in
                Button { width = w } label: {
                    Capsule().fill(width == w ? Theme.violet : Color.white.opacity(0.75))
                        .frame(width: 14, height: max(1.5, w * 400))
                        .frame(width: 18, height: 16)
                }
                .help(name)
            }
            divider
            Button(action: onUndo) { Image(systemName: "arrow.uturn.backward") }
                .disabled(!canUndo).help("Undo last mark")
            Button(action: onClear) { Image(systemName: "trash") }
                .disabled(!canUndo).help("Clear all marks")
            Button(action: onDone) { Text("Done").font(.system(size: 11, weight: .semibold)) }
                .help("Stop drawing (marks are kept)")
        }
        .buttonStyle(HoverButtonStyle(padding: 4))
        .font(.system(size: 11))
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(Capsule().fill(Color(white: 0.12).opacity(0.9)))
        .overlay(Capsule().stroke(Color.white.opacity(0.08)))
    }

    private var divider: some View {
        Divider().frame(height: 14).padding(.horizontal, 3)
    }
}

/// "Tell Claude what to do with this…  [Send to Claude]" bar under an annotated image.
struct AnnotationSendBar: View {
    var markCount: Int
    var sessionTitle: String?
    var onSend: (String) -> Void
    @State private var note = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "scribble.variable").foregroundStyle(Theme.violet)
            TextField(markCount == 0 ? "Draw on the image, then tell Claude what to do… (optional)"
                                     : "Tell Claude what to do with this… (optional)", text: $note, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .lineLimit(1...4)
                .focused($focused)
                .onSubmit(send)
            Button(action: send) {
                Label(sessionTitle.map { "Send to \($0)" } ?? "Send to Claude", systemImage: "paperplane.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.violet)
            .controlSize(.small)
            .help("Saves the marked-up image to .ade/annotations/ and sends it to Claude")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(white: 0.12).opacity(0.94)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.08)))
    }

    private func send() {
        onSend(note.trimmingCharacters(in: .whitespacesAndNewlines))
        note = ""
    }
}
