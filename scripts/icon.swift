// Draws the app icon and writes AppIcon.icns to the path given as the first argument.
import AppKit
let out = URL(fileURLWithPath: CommandLine.arguments[1])
let set = FileManager.default.temporaryDirectory.appendingPathComponent("Marka-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for (points, scale) in [16, 32, 128, 256, 512].flatMap({ p in [(p, 1), (p, 2)] }) {
    let px = points * scale, s = CGFloat(px) / 1024
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let t = NSAffineTransform(); t.scale(by: s); t.concat()
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(starting: NSColor(srgbRed: 0.16, green: 0.20, blue: 0.27, alpha: 1), ending: NSColor(srgbRed: 0.08, green: 0.10, blue: 0.15, alpha: 1))!.draw(in: tile, angle: -90)
    // The left half is source (a hash mark), the right half is the rendered page (text lines).
    NSColor(srgbRed: 0.98, green: 0.73, blue: 0.25, alpha: 1).setStroke()
    let hash = NSBezierPath(); hash.lineWidth = 46; hash.lineCapStyle = .round
    for (a, b) in [((262, 588), (482, 588)), ((242, 436), (462, 436)), ((330, 680), (290, 344)), ((434, 680), (394, 344))] {
        hash.move(to: NSPoint(x: a.0, y: a.1)); hash.line(to: NSPoint(x: b.0, y: b.1))
    }
    hash.stroke()
    NSColor.white.setFill()
    for (y, w, h) in [(620, 230, 60), (520, 230, 36), (436, 190, 36), (352, 140, 36)] {
        NSBezierPath(roundedRect: NSRect(x: 560, y: y, width: w, height: h), xRadius: CGFloat(h) / 2, yRadius: CGFloat(h) / 2).fill()
    }
    NSGraphicsContext.current?.flushGraphics()
    try rep.representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent("icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"))
}
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil"); p.arguments = ["-c", "icns", set.path, "-o", out.path]
try p.run(); p.waitUntilExit()
try FileManager.default.removeItem(at: set)
exit(p.terminationStatus)
