import AppKit
import ClaudeDiveCore

/// A pretend app drawn in memory: real Claude sees and drives it, the Mac is never touched.
@MainActor final class PretendDesktop: Desktop {
    struct Item { var id: Int; var role: String; var label: String; var frame: CGRect }
    var name = "", city = "", newsletter = false, saved = false, sent = false, moved = false
    var focus = 0
    var log: [(Double, String)] = []
    let t0 = Date()
    var userIsActive = false
    func userChangedSomething() -> Bool { false }

    var items: [Item] {
        let dx: CGFloat = moved ? 200 : 0
        return [
            Item(id: 1, role: "textfield", label: "Name: \(name)", frame: CGRect(x: 160 + dx, y: 120, width: 300, height: 34)),
            Item(id: 2, role: "textfield", label: "City: \(city)", frame: CGRect(x: 160 + dx, y: 180, width: 300, height: 34)),
            Item(id: 3, role: "checkbox", label: "Newsletter \(newsletter ? "on" : "off")", frame: CGRect(x: 160 + dx, y: 240, width: 200, height: 26)),
            Item(id: 4, role: "button", label: "Save", frame: CGRect(x: 160 + dx, y: 300, width: 100, height: 36)),
            Item(id: 5, role: "button", label: "Send", frame: CGRect(x: 280 + dx, y: 300, width: 100, height: 36)),
        ]
    }
    func prepare(seeing: Bool) async throws {}
    let appNames = ["Safari", "Google Chrome", "Notes"], isBrowser = false
    var opened = "", page: String?
    func observe(after kinds: [Action.Kind]) async -> Observation {
        let img = NSImage(size: NSSize(width: 800, height: 500), flipped: true) { _ in
            NSColor(white: 0.95, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: 800, height: 500).fill()
            let f: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 16), .foregroundColor: NSColor.black]
            ("Contact card" + (self.saved ? "   ✓ Saved" : "") + (self.sent ? "   ✓ Sent" : "")).draw(at: NSPoint(x: 160, y: 60), withAttributes: f)
            for i in self.items {
                NSColor.white.setFill(); i.frame.fill()
                (i.id == self.focus ? NSColor.systemBlue : .gray).setStroke(); NSBezierPath(rect: i.frame).stroke()
                i.label.draw(at: NSPoint(x: i.frame.minX + 8, y: i.frame.minY + 6), withAttributes: f)
            }
            return true
        }
        let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
        rep.size = NSSize(width: 800, height: 500)
        let small = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 800, pixelsHigh: 500, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: small)
        rep.draw(in: NSRect(x: 0, y: 0, width: 800, height: 500))
        NSGraphicsContext.restoreGraphicsState()
        let list = items.map { "\($0.id) \($0.role) \"\($0.label)\" \(Int($0.frame.midX)),\(Int($0.frame.midY))" }.joined(separator: "\n")
        defer { page = nil }
        var o = Observation(jpeg: small.representation(using: .jpeg, properties: [.compressionFactor: 0.7]),
                           state: "app: Contacts Demo\nwindow: Contact card\nsize: 800x500\n\(list)\n6 text \"Member handbook, 150 rules (scroll to read)\" 600,440", changed: true)
        o.text = page
        return o
    }
    func hit(_ a: Action) -> Item? { a.el.flatMap { e in items.first { $0.id == e } } ?? a.at.flatMap { p in items.first { $0.frame.contains(p) } } }
    func target(of a: Action) async -> TargetInfo {
        let i = hit(a)
        return TargetInfo(label: i?.role == "button" ? i!.label : "", role: i?.role == "button" ? "AXButton" : "AXTextField", bundleID: "demo", windowTitle: "Contact card")
    }
    func perform(_ a: Action) async throws -> String? { await go(a); return nil }
    private func go(_ a: Action) async {
        log.append((Date().timeIntervalSince(t0), "\(a.kind.rawValue) \(a.el.map { "#\($0)" } ?? "") \(a.text ?? "")"))
        try? await Task.sleep(for: .milliseconds(30))
        switch a.kind {
        case .click, .double_click:
            guard let i = hit(a) else { return }
            focus = i.id
            if i.id == 3 { newsletter.toggle() }
            if i.id == 4 { saved = true }
            if i.id == 5 { sent = true }
        case .type: if focus == 1 { name += a.text! } else if focus == 2 { city += a.text! }
        case .open_app: opened = a.name!
        case .read: page = (1...150).map { "\($0). Members may change their address at any time by writing to the office." + ($0 == 131 ? " The gate code for visitors is HARBOR-42." : "") }.joined(separator: "\n")
        case .key where Policy.normalized(a.text!) == "tab": focus += 1
        default: break
        }
    }
}

@MainActor final class Watcher: AgentDelegate {
    var final: String?, error: String?, asked: [String] = [], models: [String] = [], allow = false, toldAt: Date?, claims: [String] = []
    func agentChanged(_ phase: Agent.Phase) {}
    func agentSaid(_ text: String, final f: Bool) { claims.append(text); if toldAt == nil && (f || text.count > 3) { toldAt = Date() }; if f { final = text } }
    func agentFailed(_ message: String) { error = message }
    func agentUsage(_ u: Usage) {}
    func agentModel(_ name: String) { models.append(name) }
    func approve(_ what: String) async -> Bool { asked.append(what); return allow }
}

@MainActor func pump(_ limit: Double, until done: () -> Bool) {
    let end = Date().addingTimeInterval(limit)
    while !done() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
}

@MainActor func live(_ choice: ModelChoice) {
    print("Live run (\(choice.title), real Claude, pretend desktop)")
    let d = PretendDesktop(), w = Watcher(), a = Agent(desktop: d)
    a.delegate = w; a.choice = choice
    a.warmUp(); pump(1.5) { false }

    func ask(_ t: String) -> Double {
        w.final = nil; w.error = nil; w.toldAt = nil; d.log = []
        let s = Date()
        a.submit(t)
        pump(40) { w.final != nil || w.error != nil }
        let secs = Date().timeIntervalSince(s)
        print(String(format: "  “%@” told after %.2fs, finished %.2fs, first action %.2fs, steps: %@", t, (w.toldAt ?? Date()).timeIntervalSince(s), secs, (d.log.first?.0 ?? 0) - s.timeIntervalSince(d.t0), d.log.map(\.1).joined(separator: " | ")))
        print("    → \(w.final ?? "ERROR \(w.error ?? "timed out")")")
        return secs
    }
    _ = ask("Set the name to Ada and the city to Paris, turn the newsletter on, then save")
    check(d.name == "Ada" && d.city == "Paris" && d.newsletter && d.saved, "form filled and saved")
    check(!d.sent, "nothing sent")
    _ = ask("Now press Send")
    check(!w.asked.isEmpty && !d.sent, "Send asked first, and declining stopped it")
    _ = ask("Where is the save button? Just show me.")
    check(d.log.contains { $0.1.hasPrefix("mark") } && !d.log.contains { $0.1.hasPrefix("click") }, "points instead of clicking")

    let quick = ask("Can you open Chrome please")
    check(d.opened == "Google Chrome" && quick < 0.2, "plain requests are instant")
    _ = ask("Which app did you just open for me?")
    check(w.final?.contains("Chrome") == true, "Claude knows what the instant step did")
    _ = ask("What's the visitor gate code in the member handbook?")
    check(w.final?.contains("HARBOR-42") == true && !d.log.contains { $0.1.hasPrefix("scroll") }, "answers from a long page without scrolling")

    // Change of mind while working.
    d.name = ""; d.city = ""
    w.final = nil; w.error = nil
    a.submit("Set the name to Bob and the city to Rome")
    pump(10) { !d.log.isEmpty && d.log.count > 3 }
    d.name = ""; d.city = ""
    a.submit("Actually make the city Oslo and leave the name empty")
    pump(40) { w.final != nil || w.error != nil }
    print("    → \(w.final ?? w.error ?? "timed out")")
    check(d.city.contains("Oslo"), "a new instruction mid-task takes over (city: \(d.city), name: \(d.name))")

    w.final = nil
    a.submit("Set the city to Lima")
    pump(0.3) { false }
    a.stop()
    let n = d.log.count
    pump(3) { false }
    check(d.log.count == n && !a.isWorking, "stop means nothing more happens")
    a.reset()
}
