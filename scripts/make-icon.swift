// Draws the app icon. Usage: swift scripts/make-icon.swift <output.iconset>
import AppKit

let output = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)

func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let transform = NSAffineTransform()
    transform.scale(by: CGFloat(px) / 1024)
    transform.concat()

    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(starting: color(0x0A3D91), ending: color(0x4FA3F7))!.draw(in: tile, angle: 90)
    tile.addClip()

    // The floor, seen from a little above.
    color(0xFFFFFF, 0.13).setFill()
    NSBezierPath(ovalIn: NSRect(x: 190, y: 196, width: 644, height: 128)).fill()

    // An arm with three joints that reaches to the right.
    let shoulder = NSPoint(x: 400, y: 412), elbow = NSPoint(x: 494, y: 700), wrist = NSPoint(x: 706, y: 562)
    func line(_ points: [NSPoint], _ width: CGFloat, _ paint: NSColor) {
        let path = NSBezierPath()
        path.move(to: points[0]); points.dropFirst().forEach { path.line(to: $0) }
        path.lineWidth = width; path.lineCapStyle = .round; path.lineJoinStyle = .round
        paint.setStroke(); path.stroke()
    }
    let white = color(0xFFFFFF), shade = color(0xD5E6FB)
    shade.setFill()
    NSBezierPath(roundedRect: NSRect(x: 288, y: 246, width: 224, height: 62), xRadius: 26, yRadius: 26).fill()
    line([NSPoint(x: 400, y: 330), shoulder], 122, shade)
    // The gripper, open and pointing down.
    line([wrist, NSPoint(x: 706, y: 468)], 54, shade)
    line([NSPoint(x: 662, y: 392), NSPoint(x: 662, y: 456), NSPoint(x: 750, y: 456), NSPoint(x: 750, y: 392)], 36, white)
    line([shoulder, elbow], 104, white)
    line([elbow, wrist], 84, white)
    for (center, radius) in [(shoulder, 76), (elbow, 66), (wrist, 54)] as [(NSPoint, CGFloat)] {
        func disc(_ r: CGFloat, _ paint: NSColor) { paint.setFill(); NSBezierPath(ovalIn: NSRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)).fill() }
        disc(radius, color(0x12305F)); disc(radius * 0.46, color(0xFF9F2E))
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: URL(fileURLWithPath: "\(output)/icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: URL(fileURLWithPath: "\(output)/icon_\(size)x\(size)@2x.png"))
}
