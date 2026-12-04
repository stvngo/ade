// Renders Resources/AppIcon.icns: a translucent-looking dark squircle with a terminal prompt
// and three "agent" dots. Run: swift scripts/make-icon.swift
import AppKit

func render(_ size: CGFloat) -> NSImage {
    let img = NSImage(size: NSSize(width: size, height: size))
    img.lockFocus()
    let s = size
    let inset = s * 0.09
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let path = NSBezierPath(roundedRect: rect, xRadius: s * 0.2, yRadius: s * 0.2)

    NSGraphicsContext.current?.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.012)
    shadow.shadowBlurRadius = s * 0.03
    shadow.set()
    NSGradient(colors: [NSColor(red: 0.20, green: 0.21, blue: 0.27, alpha: 1),
                        NSColor(red: 0.09, green: 0.10, blue: 0.13, alpha: 1)])!.draw(in: path, angle: -90)
    NSGraphicsContext.current?.restoreGraphicsState()

    NSColor.white.withAlphaComponent(0.10).setStroke()
    path.lineWidth = max(1, s * 0.006)
    path.stroke()

    // ">" chevron
    let violet = NSColor(red: 0.62, green: 0.55, blue: 0.98, alpha: 1)
    let chevron = NSBezierPath()
    chevron.move(to: NSPoint(x: s * 0.27, y: s * 0.62))
    chevron.line(to: NSPoint(x: s * 0.42, y: s * 0.50))
    chevron.line(to: NSPoint(x: s * 0.27, y: s * 0.38))
    chevron.lineWidth = s * 0.055
    chevron.lineCapStyle = .round
    chevron.lineJoinStyle = .round
    violet.setStroke()
    chevron.stroke()

    // cursor bar
    let bar = NSBezierPath(roundedRect: NSRect(x: s * 0.47, y: s * 0.355, width: s * 0.2, height: s * 0.05),
                           xRadius: s * 0.025, yRadius: s * 0.025)
    NSColor.white.withAlphaComponent(0.85).setFill()
    bar.fill()

    // three agent dots: working, finished, idle
    let colors = [NSColor(red: 0.40, green: 0.62, blue: 1, alpha: 1),
                  NSColor(red: 0.36, green: 0.80, blue: 0.47, alpha: 1),
                  NSColor(red: 0.98, green: 0.66, blue: 0.30, alpha: 1)]
    for (i, c) in colors.enumerated() {
        c.setFill()
        let d = s * 0.065
        NSBezierPath(ovalIn: NSRect(x: s * 0.62 + CGFloat(i) * d * 1.45 - s * 0.1, y: s * 0.64, width: d, height: d)).fill()
    }
    img.unlockFocus()
    return img
}

let fm = FileManager.default
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? fm.removeItem(at: iconset)
try! fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = CGFloat(base * scale)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(px), pixelsHigh: Int(px), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        render(px).draw(in: NSRect(x: 0, y: 0, width: px, height: px))
        NSGraphicsContext.restoreGraphicsState()
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! rep.representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
    }
}
let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/AppIcon.icns")
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", out.path]
try! task.run(); task.waitUntilExit()
print("Wrote \(out.path)")
