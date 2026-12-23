import AppKit

// Draw the icon at each backing scale, so the small sizes stay sharp.
func drawIcon(_ pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)!
    let scale = CGFloat(pixels) / 1024
    NSGraphicsContext.current!.cgContext.scaleBy(x: scale, y: scale)
    func panel(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ radius: Double) -> NSBezierPath {
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: radius, yRadius: radius)
    }
    let bg = panel(99, 99, 826, 826, 189)
    let shadow = NSShadow()
    shadow.shadowBlurRadius = 20 * scale
    shadow.shadowOffset = NSSize(width: 0, height: -9 * scale)
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.4)
    NSGraphicsContext.saveGraphicsState()
    shadow.set()
    NSColor.black.setFill()
    bg.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [NSColor(srgbRed: 0.15, green: 0.34, blue: 0.97, alpha: 1),
                        NSColor(srgbRed: 0.17, green: 0.86, blue: 0.96, alpha: 1)])!.draw(in: bg, angle: 68)
    NSGraphicsContext.saveGraphicsState()
    let rotate = NSAffineTransform()
    rotate.translateX(by: 463, yBy: 510)
    rotate.rotate(byDegrees: -13)
    rotate.concat()
    let shell = panel(-146, -321, 292, 642, 63)
    shadow.shadowOffset = NSSize(width: 5 * scale, height: -19 * scale)
    shadow.shadowBlurRadius = 32 * scale
    shadow.set()
    NSColor(white: 0.09, alpha: 1).setFill()
    shell.fill()
    NSShadow().set()
    NSColor.white.withAlphaComponent(0.7).setStroke()
    shell.lineWidth = 7
    shell.stroke()
    NSColor(white: 0.29, alpha: 1).setFill()
    panel(-129, 69, 258, 235, 46).fill()
    NSColor(white: 0.88, alpha: 1).setFill()
    for y in [Double(-38), -163] {
        for x in [Double(-63), 63] { panel(x - 43, y - 43, 86, 86, 43).fill() }
    }
    NSGraphicsContext.restoreGraphicsState()
    let cursor = NSBezierPath()
    cursor.move(to: NSPoint(x: 556, y: 566))
    for point in [(817, 413), (705, 394), (783, 270), (716, 230), (638, 354), (572, 266)] {
        cursor.line(to: NSPoint(x: point.0, y: point.1))
    }
    cursor.close()
    cursor.lineJoinStyle = .round
    cursor.lineWidth = 25
    NSColor(white: 0.14, alpha: 1).setStroke()
    cursor.stroke()
    NSColor.white.setFill()
    cursor.fill()
    return bitmap.representation(using: .png, properties: [:])!
}

let path = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let file = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try drawIcon(size * scale).write(to: path.appendingPathComponent(file))
    }
}
