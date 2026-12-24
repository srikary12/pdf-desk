import AppKit
// Draws the app icon: two stacked pages with an open padlock. Usage: make-icon <out.iconset>
let dir = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
func icon(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    c.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    func rr(_ r: CGRect, _ rad: CGFloat, _ col: NSColor) { col.setFill(); NSBezierPath(roundedRect: r, xRadius: rad, yRadius: rad).fill() }
    rr(CGRect(x: 100, y: 100, width: 824, height: 824), 185, NSColor(srgbRed: 0.09, green: 0.33, blue: 0.36, alpha: 1))
    c.saveGState(); c.translateBy(x: 470, y: 520); c.rotate(by: 0.14)
    rr(CGRect(x: -210, y: -270, width: 420, height: 540), 28, NSColor(srgbRed: 0.55, green: 0.76, blue: 0.75, alpha: 1)); c.restoreGState()
    rr(CGRect(x: 320, y: 235, width: 420, height: 540), 28, .white)
    for (i, w) in [290, 290, 190].enumerated() { rr(CGRect(x: 385, y: 675 - CGFloat(i) * 62, width: CGFloat(w), height: 24), 12, NSColor(white: 0.8, alpha: 1)) }
    let coral = NSColor(srgbRed: 0.95, green: 0.42, blue: 0.3, alpha: 1)
    coral.setStroke()
    let s = NSBezierPath(); s.lineWidth = 40; s.lineCapStyle = .round
    s.move(to: CGPoint(x: 580, y: 400)); s.line(to: CGPoint(x: 580, y: 455))
    s.appendArc(withCenter: CGPoint(x: 655, y: 455), radius: 75, startAngle: 180, endAngle: 20, clockwise: true); s.stroke()
    rr(CGRect(x: 540, y: 190, width: 270, height: 215), 40, coral)
    rr(CGRect(x: 660, y: 265, width: 30, height: 70), 15, .white)
    return rep.representation(using: .png, properties: [:])!
}
for s in [16, 32, 128, 256, 512] {
    try icon(s).write(to: dir.appendingPathComponent("icon_\(s)x\(s).png"))
    try icon(s * 2).write(to: dir.appendingPathComponent("icon_\(s)x\(s)@2x.png"))
}
