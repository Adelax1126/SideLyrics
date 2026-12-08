// Draws the app icon and writes Resources/AppIcon.icns.
// Usage: swift Scripts/make-icon.swift [preview.png]
//
// Drawn by hand rather than from SF Symbols, whose licence does not allow them in app icons.
import AppKit

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

func capsule(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: h / 2, yRadius: h / 2)
}

/// Draws on a 1024-point canvas, origin at the bottom left.
func drawIcon() {
    // macOS icon grid: an 824-point rounded square centred on the canvas, with a soft shadow.
    let body = NSRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor(white: 0, alpha: 0.3)
    shadow.shadowOffset = NSSize(width: 0, height: -10)
    shadow.shadowBlurRadius = 24
    shadow.set()
    rgb(0x1a1640).setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    shape.addClip()
    NSGradient(colors: [rgb(0x2b2170), rgb(0x141233)])!.draw(in: body, angle: -90)

    // Beamed pair of notes.
    NSColor.white.setFill()
    let stem: CGFloat = 30, top: CGFloat = 800
    let heads = [NSPoint(x: 404, y: 582), NSPoint(x: 600, y: 552)]
    for head in heads {
        let oval = NSBezierPath(ovalIn: NSRect(x: -62, y: -44, width: 124, height: 88))
        var t = AffineTransform(translationByX: head.x, byY: head.y)
        t.rotate(byDegrees: 22)
        oval.transform(using: t)
        oval.fill()
        NSBezierPath(rect: NSRect(x: head.x + 58 - stem, y: head.y + 10, width: stem, height: top - 20 - head.y - 10)).fill()
    }
    let left = heads[0].x + 58 - stem, right = heads[1].x + 58
    let beam = NSBezierPath()
    beam.move(to: NSPoint(x: left, y: top + 34)); beam.line(to: NSPoint(x: right, y: top - 2))
    beam.line(to: NSPoint(x: right, y: top - 72)); beam.line(to: NSPoint(x: left, y: top - 36)); beam.close()
    beam.fill()

    // Lyric lines, centred like the overlay: the current one part sung, the next one dim.
    let current = capsule(222, 340, 580, 72)
    rgb(0xffffff, 0.26).setFill()
    current.fill()
    NSGraphicsContext.saveGraphicsState()
    current.addClip()
    NSGradient(colors: [rgb(0x5ee7ff), rgb(0xff6ad5)])!.draw(in: NSRect(x: 222, y: 340, width: 368, height: 72), angle: 0)
    NSGraphicsContext.restoreGraphicsState()
    rgb(0xffffff, 0.2).setFill()
    capsule(322, 226, 380, 50).fill()
    NSGraphicsContext.restoreGraphicsState()
}

func png(size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: size, height: size)
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    let scale = CGFloat(size) / 1024
    context.cgContext.scaleBy(x: scale, y: scale)
    drawIcon()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try png(size: base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try png(size: base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
if CommandLine.arguments.count > 1 {
    try png(size: 1024).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
}
let output = root.appendingPathComponent("Resources/AppIcon.icns")
try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try iconutil.run()
iconutil.waitUntilExit()
print("Wrote \(output.path)")
