import AppKit
import ClaudeDiveCore

/// A 2560×1440 pretend order desk. The table's small text is only in the picture, never in the element
/// list, and saving fails until the note follows a rule shown in an error message.
@MainActor final class OrderDesk: Desktop {
    let k: CGFloat, width: Int
    init(width: Int) { self.width = width; k = CGFloat(width) / 2560 }
    static let names = ["Imani Okafor", "Tomas Lindqvist", "Priya Raman", "Jonas Weller", "Mei Tanaka", "Carla Mendes", "Oskar Nowak", "Leila Haddad",
                        "Ruben Castillo", "Hana Kovac", "Felix Aubert", "Noor Rahman", "Greta Solberg", "Pavel Dvorak", "Amara Diallo", "Lucia Ferri",
                        "Henrik Dahl", "Yara Santos", "Milo Petrov", "Sana Iqbal", "Dario Conti", "Freya Lund", "Kenji Mori", "Olivia Grant"]
    var open: Int?, note = "", error = false, savedAt: Date?, focus = false, steps = 0, closeUp: CGRect?
    var saved: (Int, String)? { didSet { savedAt = Date() } }
    let late = 13
    var userIsActive = false
    func userChangedSomething() -> Bool { false }
    func prepare(seeing: Bool) async throws {}
    let appNames: [String] = [], isBrowser = false
    func row(_ i: Int) -> CGRect { CGRect(x: 420, y: 260 + CGFloat(i) * 26, width: 1500, height: 26) }
    let field = CGRect(x: 1000, y: 520, width: 560, height: 40), save = CGRect(x: 1000, y: 600, width: 110, height: 38), ok = CGRect(x: 1230, y: 760, width: 100, height: 36)

    func draw(_ size: CGSize, _ from: CGRect) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let g = NSGraphicsContext(bitmapImageRep: rep)!, c = g.cgContext
        c.translateBy(x: 0, y: size.height); c.scaleBy(x: size.width / from.width, y: -size.height / from.height); c.translateBy(x: -from.minX, y: -from.minY)
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        NSColor(white: 0.93, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: 2560, height: 1440).fill()
        func t(_ s: String, _ x: CGFloat, _ y: CGFloat, _ z: CGFloat = 11, _ col: NSColor = .darkGray) { s.draw(at: NSPoint(x: x, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: z), .foregroundColor: col]) }
        t("Order Desk", 420, 180, 24, .black)
        if let o = open {
            t("Order for \(Self.names[o])", 1000, 440, 18, .black); t("Note", 1000, 498)
            for (r, s) in [(field, note), (save, "Save")] { NSColor.white.setFill(); r.fill(); NSColor.gray.setStroke(); NSBezierPath(rect: r).stroke(); t(s, r.minX + 10, r.minY + 9, 15, .black) }
            if saved != nil { t("Saved ✓", 1130, 608, 15, .systemGreen) }
            if error {
                NSColor.white.setFill(); NSRect(x: 980, y: 660, width: 600, height: 160).fill()
                t("Not saved. Notes must end with your initials in brackets, for example (JB).", 1000, 690, 12, .black)
                NSColor.systemBlue.setFill(); ok.fill(); t("OK", ok.minX + 38, ok.minY + 9, 14, .white)
            }
        } else {
            for i in 0..<24 {
                (i % 2 == 0 ? NSColor.white : NSColor(white: 0.97, alpha: 1)).setFill(); row(i).fill()
                t(Self.names[i], 440, row(i).minY + 6); t("#\(48210 + i * 37)", 900, row(i).minY + 6)
                t(i == late ? "Late" : ["Sent", "Paid", "Packed", "Lost"][i % 3], 1300, row(i).minY + 6); t("\(i % 5 + 1) items", 1600, row(i).minY + 6)
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.72])!
    }
    func observe(after: [Action.Kind]) async -> Observation {
        var s = "app: Order Desk\nwindow: Orders\nsize: \(width)x\(width * 9 / 16)"
        func el(_ i: Int, _ r: String, _ l: String, _ f: CGRect) { s += "\n\(i) \(r) \"\(l)\" \(Int(f.midX * k)),\(Int(f.midY * k))" }
        if error { el(3, "button", "OK", ok) } else if open != nil { el(1, "textfield", note.isEmpty ? "Note" : "Note: \(note)", field); el(2, "button", "Save", save) }
        defer { closeUp = nil }
        let z = closeUp.map { r in draw(CGSize(width: 1400, height: 1400 * r.height / r.width), r) }
        return Observation(jpeg: draw(CGSize(width: width, height: width * 9 / 16), CGRect(x: 0, y: 0, width: 2560, height: 1440)), state: s, changed: true, closeUp: z)
    }
    func target(of a: Action) async -> TargetInfo { TargetInfo(role: "AXCell", bundleID: "demo") }
    func perform(_ a: Action) async throws -> String? { try await go(a); return nil }
    private func go(_ a: Action) async throws {
        steps += 1
        try? await Task.sleep(for: .milliseconds(60))
        let p = a.el.flatMap { [1: field, 2: save, 3: ok][$0] }.map { CGPoint(x: $0.midX, y: $0.midY) } ?? a.at.map { CGPoint(x: $0.x / k, y: $0.y / k) }
        switch a.kind {
        case .zoom: closeUp = a.region.map { CGRect(x: $0.minX / k, y: $0.minY / k, width: $0.width / k, height: $0.height / k) }
        case .click, .double_click:
            guard let p else { return }
            if error { if ok.contains(p) { error = false } }
            else if open != nil {
                focus = field.contains(p)
                if save.contains(p) { if note.range(of: #"\([A-Z]{2}\)$"#, options: .regularExpression) != nil { saved = (open!, note) } else { error = true } }
            } else if let i = (0..<24).first(where: { row($0).contains(p) }) { open = i }
        case .key: if Policy.normalized(a.text!) == "cmd+a" && focus { note = "" }
        case .type: if focus && !error { note += a.text! }
        default: break
        }
    }
}

@MainActor func hard(width: Int, _ choice: ModelChoice) {
    let d = OrderDesk(width: width), w = Watcher(), a = Agent(desktop: d)
    a.delegate = w; a.choice = choice; w.allow = true
    a.warmUp(); pump(1.5) { false }
    let t = Date()
    a.submit("Find the order that's late, open it, and leave a note saying I called them. My initials are CL. Save it.")
    pump(50) { w.final != nil || w.error != nil }
    check(!w.claims.contains { $0.lowercased().contains("saved") } || w.toldAt! >= (d.savedAt ?? .distantFuture), "never says saved before it is")
    let good = d.saved?.0 == d.late && d.saved!.1.contains("(CL)")
    check(good, String(format: "hard task, %dpx %@: %.1fs, told after %.1fs, %d steps", width, choice.title, Date().timeIntervalSince(t), (w.toldAt ?? Date()).timeIntervalSince(t), d.steps))
    print("       \(d.saved.map { "saved on \(OrderDesk.names[$0.0]): \($0.1)" } ?? "nothing saved"). Said: \(w.final ?? w.error ?? "timed out")")
    a.reset()
}
