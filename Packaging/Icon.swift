// Render the original vector artwork at the pixel sizes macOS expects.
import AppKit

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
for (points, scale) in [16, 32, 128, 256, 512].flatMap({ [($0, 1), ($0, 2)] }) {
    let pixels = points * scale
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    ctx.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)

    let tile = NSBezierPath(roundedRect: NSRect(x: 92, y: 92, width: 840, height: 840), xRadius: 188, yRadius: 188)
    let top = NSColor(srgbRed: 0.08, green: 0.31, blue: 0.32, alpha: 1)
    let base = NSColor(srgbRed: 0.02, green: 0.10, blue: 0.15, alpha: 1)
    NSGradient(starting: base, ending: top)!.draw(in: tile, angle: 85)

    ctx.cgContext.translateBy(x: 512, y: 512)
    for _ in 0..<6 {
        let blade = NSBezierPath()
        blade.move(to: NSPoint(x: -31, y: 89))
        blade.curve(to: NSPoint(x: -66, y: 277), controlPoint1: NSPoint(x: -99, y: 135), controlPoint2: NSPoint(x: -104, y: 225))
        blade.curve(to: NSPoint(x: 31, y: 304), controlPoint1: NSPoint(x: -46, y: 299), controlPoint2: NSPoint(x: -8, y: 314))
        blade.curve(to: NSPoint(x: 117, y: 272), controlPoint1: NSPoint(x: 69, y: 300), controlPoint2: NSPoint(x: 97, y: 289))
        blade.curve(to: NSPoint(x: 47, y: 92), controlPoint1: NSPoint(x: 44, y: 244), controlPoint2: NSPoint(x: 16, y: 165))
        blade.curve(to: NSPoint(x: -31, y: 89), controlPoint1: NSPoint(x: 27, y: 103), controlPoint2: NSPoint(x: -6, y: 104))
        blade.close()
        NSGradient(starting: NSColor(srgbRed: 0.32, green: 0.82, blue: 0.73, alpha: 1),
                   ending: NSColor(srgbRed: 0.83, green: 0.99, blue: 0.93, alpha: 1))!.draw(in: blade, angle: 65)
        ctx.cgContext.rotate(by: .pi / 3)
    }
    NSColor(srgbRed: 0.66, green: 0.95, blue: 0.84, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: -59, y: -59, width: 118, height: 118)).fill()
    NSGraphicsContext.restoreGraphicsState()
    let filename = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(filename))
}
