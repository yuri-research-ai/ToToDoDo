// Draws the app icon and writes Resources/AppIcon.icns.
//   swift scripts/make-icon.swift
import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    let inset = s * 0.1
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let shape = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
    NSGradient(colors: [NSColor(red: 0.36, green: 0.42, blue: 0.98, alpha: 1),
                        NSColor(red: 0.62, green: 0.30, blue: 0.93, alpha: 1)])!
        .draw(in: shape, angle: -60)

    // Three rows: two checked, one open.
    let rowH = rect.height * 0.16
    let left = rect.minX + rect.width * 0.2
    for i in 0..<3 {
        let y = rect.maxY - rect.height * (0.28 + CGFloat(i) * 0.22)
        let box = NSRect(x: left, y: y - rowH / 2, width: rowH, height: rowH)
        let b = NSBezierPath(roundedRect: box, xRadius: rowH * 0.25, yRadius: rowH * 0.25)
        NSColor.white.setStroke()
        b.lineWidth = s * 0.018
        b.stroke()
        if i < 2 {
            let c = NSBezierPath()
            c.move(to: NSPoint(x: box.minX + rowH * 0.2, y: box.midY))
            c.line(to: NSPoint(x: box.minX + rowH * 0.45, y: box.minY + rowH * 0.22))
            c.line(to: NSPoint(x: box.maxX + rowH * 0.1, y: box.maxY + rowH * 0.15))
            c.lineWidth = s * 0.03
            c.lineCapStyle = .round
            c.lineJoinStyle = .round
            c.stroke()
        }
        let bar = NSRect(x: box.maxX + rowH * 0.6, y: y - rowH * 0.12, width: rect.width * (i == 2 ? 0.3 : 0.4), height: rowH * 0.24)
        NSColor.white.withAlphaComponent(i < 2 ? 0.55 : 0.95).setFill()
        NSBezierPath(roundedRect: bar, xRadius: rowH * 0.12, yRadius: rowH * 0.12).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try draw(base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try draw(base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let out = root.appendingPathComponent("Resources/AppIcon.icns")
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", out.path]
try p.run()
p.waitUntilExit()
print(p.terminationStatus == 0 ? "wrote \(out.path)" : "iconutil failed")
