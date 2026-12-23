import AppKit

enum Palette {
    static let coral = NSColor(srgbRed: 0.95, green: 0.51, blue: 0.39, alpha: 1)
    static let cream = NSColor(srgbRed: 0.98, green: 0.94, blue: 0.90, alpha: 1)
    static let ink = NSColor(srgbRed: 0.12, green: 0.10, blue: 0.095, alpha: 1)
}

/// A click-through layer over the display: edge glow, Claude's pointer, and drawn marks.
@MainActor final class Overlay {
    private let window: NSWindow
    private let root = CALayer(), glow = CALayer(), pointer = CALayer(), marks = CALayer()
    private var display: CGRect = .zero

    init() {
        window = NSWindow(contentRect: NSScreen.main?.frame ?? .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let v = NSView()
        v.wantsLayer = true
        v.layer = root
        window.contentView = v
        root.addSublayer(glow); root.addSublayer(marks); root.addSublayer(pointer)
        glow.borderColor = Palette.coral.withAlphaComponent(0.75).cgColor
        glow.borderWidth = 2.5
        glow.cornerRadius = 12
        glow.shadowColor = Palette.coral.cgColor
        glow.shadowOpacity = 0.9
        glow.shadowRadius = 14
        glow.shadowOffset = .zero
        glow.opacity = 0

        pointer.addSublayer(Self.arrow())
        pointer.opacity = 0
    }

    static func arrow() -> CAShapeLayer {
        // A plain arrow, a little larger than the system one so it covers it.
        let arrow = CAShapeLayer(), p = CGMutablePath()
        p.addLines(between: [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: -25), CGPoint(x: 6.6, y: -19.2), CGPoint(x: 18, y: -18.4)])
        p.closeSubpath()
        arrow.path = p
        arrow.fillColor = Palette.coral.cgColor
        arrow.strokeColor = NSColor.white.cgColor
        arrow.lineWidth = 1.6
        arrow.lineJoin = .round
        arrow.shadowColor = NSColor.black.cgColor
        arrow.shadowOpacity = 0.35; arrow.shadowRadius = 3; arrow.shadowOffset = CGSize(width: 0, height: -1.5)
        return arrow
    }

    func show(on id: CGDirectDisplayID) {
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }) else { return }
        display = CGDisplayBounds(id)
        window.setFrame(screen.frame, display: false)
        still { glow.frame = CGRect(origin: .zero, size: screen.frame.size).insetBy(dx: 1, dy: 1); marks.frame = root.bounds }
        window.orderFrontRegardless()
    }

    var working = false {
        didSet {
            guard working != oldValue else { return }
            fade(glow, to: working ? 1 : 0)
            if !working { fade(pointer, to: 0) }
            if working && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let a = CABasicAnimation(keyPath: "shadowOpacity")
                a.fromValue = 0.45; a.toValue = 1; a.duration = 1.3; a.autoreverses = true; a.repeatCount = .infinity
                glow.add(a, forKey: "breathe")
            } else { glow.removeAnimation(forKey: "breathe") }
        }
    }

    private func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - display.minX, y: display.height - (p.y - display.minY)) }
    private func still(_ f: () -> Void) {
        CATransaction.begin(); CATransaction.setDisableActions(true); f(); CATransaction.commit()
    }
    private func fade(_ l: CALayer, to v: Float) {
        CATransaction.begin(); CATransaction.setAnimationDuration(0.25); l.opacity = v; CATransaction.commit()
    }

    func movePointer(to p: CGPoint) {
        still { pointer.position = local(p) }
        if pointer.opacity == 0 && working { fade(pointer, to: 1) }
    }

    func ripple(at p: CGPoint) {
        let r = CAShapeLayer()
        r.path = CGPath(ellipseIn: CGRect(x: -12, y: -12, width: 24, height: 24), transform: nil)
        r.fillColor = nil; r.strokeColor = Palette.coral.cgColor; r.lineWidth = 2
        r.position = local(p)
        r.opacity = 0
        root.addSublayer(r)
        CATransaction.begin()
        CATransaction.setCompletionBlock { r.removeFromSuperlayer() }
        let s = CABasicAnimation(keyPath: "transform.scale"); s.fromValue = 0.3; s.toValue = 1.5
        let o = CABasicAnimation(keyPath: "opacity"); o.fromValue = 1; o.toValue = 0
        let g = CAAnimationGroup(); g.animations = [s, o]; g.duration = 0.3
        r.add(g, forKey: nil)
        CATransaction.commit()
    }

    var hasMarks: Bool { !(marks.sublayers ?? []).isEmpty }
    func clearMarks() { marks.sublayers?.forEach { $0.removeFromSuperlayer() } }

    func mark(_ f: CGRect, shape: String, note: String) {
        let c = local(CGPoint(x: f.midX, y: f.midY))
        let w = max(f.width, 30) + 16, h = max(f.height, 30) + 16
        let box = CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
        let l = CAShapeLayer()
        var anchor = CGPoint(x: box.midX, y: box.minY - 8)
        switch shape {
        case "arrow":
            let p = CGMutablePath(), tip = CGPoint(x: box.midX, y: box.minY), from = CGPoint(x: tip.x + 50, y: tip.y - 70)
            p.move(to: from); p.addQuadCurve(to: tip, control: CGPoint(x: tip.x + 4, y: tip.y - 50))
            p.move(to: CGPoint(x: tip.x - 11, y: tip.y - 14)); p.addLine(to: tip); p.addLine(to: CGPoint(x: tip.x + 13, y: tip.y - 11))
            l.path = p
            anchor = CGPoint(x: from.x, y: from.y - 6)
        case "box": l.path = CGPath(roundedRect: box, cornerWidth: 9, cornerHeight: 9, transform: nil)
        default: l.path = CGPath(ellipseIn: box.insetBy(dx: -box.width * 0.08, dy: -box.height * 0.12), transform: nil); anchor.y -= box.height * 0.12
        }
        l.fillColor = nil; l.strokeColor = Palette.coral.cgColor; l.lineWidth = 4; l.lineCap = .round; l.lineJoin = .round
        l.shadowColor = NSColor.black.cgColor; l.shadowOpacity = 0.3; l.shadowRadius = 3; l.shadowOffset = .zero
        marks.addSublayer(l)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let a = CABasicAnimation(keyPath: "strokeEnd"); a.fromValue = 0; a.toValue = 1; a.duration = 0.45
            a.timingFunction = CAMediaTimingFunction(name: .easeOut)
            l.add(a, forKey: nil)
        }
        guard !note.isEmpty else { return }
        let font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        let size = (note as NSString).boundingRect(with: CGSize(width: 260, height: 200), options: .usesLineFragmentOrigin, attributes: [.font: font]).size
        let plate = CALayer(), text = CATextLayer()
        let pw = ceil(size.width) + 22, ph = ceil(size.height) + 14
        var y = anchor.y - ph
        if y < 8 { y = box.maxY + 10 }
        plate.frame = CGRect(x: min(max(8, anchor.x - pw / 2), root.bounds.width - pw - 8), y: y, width: pw, height: ph)
        plate.backgroundColor = Palette.ink.cgColor; plate.cornerRadius = 9
        text.string = NSAttributedString(string: note, attributes: [.font: font, .foregroundColor: Palette.cream])
        text.isWrapped = true
        text.contentsScale = window.backingScaleFactor
        text.frame = plate.bounds.insetBy(dx: 11, dy: 7)
        plate.addSublayer(text)
        marks.addSublayer(plate)
    }
}
