// Draws the ClaudeDive icon: a coral falling arc ending in a chevron, on ink.
import AppKit
let dir = CommandLine.arguments[1]
func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    c.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    let plate = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 190, yRadius: 190)
    NSGradient(starting: NSColor(red: 0.20, green: 0.16, blue: 0.15, alpha: 1), ending: NSColor(red: 0.09, green: 0.07, blue: 0.07, alpha: 1))!.draw(in: plate, angle: -90)
    func pt(_ t: CGFloat) -> NSPoint { NSPoint(x: 270 + 370 * t, y: 740 - 400 * t * t) }
    for i in 0..<7 {
        let t = CGFloat(i) / 7.6, r = 16 + 26 * t
        NSColor(red: 0.95, green: 0.52, blue: 0.40, alpha: 0.25 + 0.75 * t).setFill()
        let p = pt(t)
        NSBezierPath(ovalIn: NSRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)).fill()
    }
    let v = NSBezierPath()
    v.move(to: NSPoint(x: 500, y: 330)); v.line(to: NSPoint(x: 700, y: 262)); v.line(to: NSPoint(x: 742, y: 470))
    v.lineWidth = 74; v.lineCapStyle = .round; v.lineJoinStyle = .round
    NSColor(red: 0.99, green: 0.94, blue: 0.89, alpha: 1).setStroke(); v.stroke()
    NSGraphicsContext.current!.flushGraphics()
    return rep.representation(using: .png, properties: [:])!
}
for s in [16, 32, 128, 256, 512] {
    try! draw(s).write(to: URL(fileURLWithPath: "\(dir)/icon_\(s)x\(s).png"))
    try! draw(s * 2).write(to: URL(fileURLWithPath: "\(dir)/icon_\(s)x\(s)@2x.png"))
}
