import AppKit
import ClaudeDiveCore
import SwiftUI

@MainActor enum Snapshots {
    static func write(to dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let m = AppModel()
        shot(BarView(m: m), "\(dir)/1-idle.png")
        m.micOn = true; m.level = 0.5; m.heard = "Turn on dark mode and then open"
        shot(BarView(m: m), "\(dir)/2-listening.png")
        m.micOn = false; m.heard = ""; m.phase = .acting("Clicking “Appearance”"); m.activeModel = "Haiku"
        shot(BarView(m: m), "\(dir)/3-working.png")
        m.phase = .asking(""); m.approval = "Send “Running ten minutes late, sorry!” to Dana in Messages"
        shot(BarView(m: m), "\(dir)/4-approval.png")
        m.approval = nil; m.phase = .idle; m.reply = "Dark mode is on. It's in System Settings under Appearance if you want to switch back."
        shot(BarView(m: m), "\(dir)/5-reply.png")
        m.reply = ""; m.problem = "ClaudeDive needs Accessibility. Open Setup to turn it on."
        shot(BarView(m: m), "\(dir)/6-problem.png")
        m.account = .signedOut
        shot(SetupView(m: m) {}, "\(dir)/7-setup.png")
        m.usage = Usage(fiveHour: 0.33, week: 0.12)
        shot(SettingsView(m: m), "\(dir)/8-settings.png")
    }
    static func pointer(to dir: String) {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 480, pixelsHigh: 240, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let c = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
        c.setFillColor(gray: 1, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: 240, height: 240))
        c.setFillColor(gray: 0.12, alpha: 1); c.fill(CGRect(x: 240, y: 0, width: 240, height: 240))
        for x in [80.0, 320.0] { c.saveGState(); c.translateBy(x: x, y: 185); c.scaleBy(x: 5, y: 5); Overlay.arrow().render(in: c); c.restoreGState() }
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/pointer.png"))
    }

    /// Takes the real bar window through a run of state changes and checks it always fits its content.
    static func panel(_ d: AppDelegate, to dir: String) -> Bool {
        let m = d.m
        d.makePanel()
        let steps: [(String, () -> Void)] = [
            ("idle", {}),
            ("working", { m.phase = .acting("Opening Google Chrome") }),
            ("approval", { m.approval = "Send “Running ten minutes late, sorry!” to Dana in Messages" }),
            ("reply", { m.approval = nil; m.phase = .idle; m.reply = "Outlook is open in your Chrome tab, showing your inbox." }),
            ("reply-notice", { m.notice = "You've used 52% of your Claude plan's 5-hour limit." }),
            ("long-reply", { m.reply = String(repeating: "This is a longer answer that wraps over several lines. ", count: 8) }),
            ("very-long", { m.reply = String(repeating: "This one is long enough to scroll inside its card. ", count: 30) }),
            ("back-to-idle", { m.reply = ""; m.notice = "" }),
        ]
        var good = true, top: CGFloat?
        for (i, (name, change)) in steps.enumerated() {
            change()
            for _ in 0..<12 { d.panel.contentView?.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            let v = d.panel.contentView!, need = NSHostingView(rootView: BarView(m: m)).fittingSize.height
            let fits = abs(v.frame.height - need) < 1.5 && (top == nil || abs(d.panel.frame.maxY - top!) < 0.5)
            top = d.panel.frame.maxY
            good = good && fits
            print(fits ? "  ok  " : "  FAIL", name, "window \(Int(v.frame.height)), content \(Int(need)), top edge \(Int(top!))")
            if let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/panel-\(i + 1)-\(name).png"))
            }
        }
        return good
    }

    private static func shot(_ v: some View, _ path: String) {
        let h = NSHostingView(rootView: v.background(Color(white: 0.8)))
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: h.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        w.contentView = h
        h.frame.size = h.fittingSize
        h.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        guard let rep = h.bitmapImageRepForCachingDisplay(in: h.bounds) else { return }
        h.cacheDisplay(in: h.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
