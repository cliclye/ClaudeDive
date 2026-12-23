import Foundation

/// Requests so plain that no thinking is needed. They run at once, without asking Claude.
/// Anything not matched exactly goes to Claude as usual.
public enum Reflex {
    public struct Match: Equatable { public var action: Action; public var said: String }

    static let lead = ["hey claude", "claude", "okay", "ok", "can you", "could you", "would you", "please", "just", "now"]
    static let trail = ["please", "for me", "now", "real quick", "app"]

    public static func match(_ request: String, apps: [String], inBrowser: Bool) -> Match? {
        var t = Turn.plain(request)
        var trimmed = true
        while trimmed {
            trimmed = false
            for l in lead where t.hasPrefix(l + " ") { t.removeFirst(l.count + 1); trimmed = true }
            for e in trail where t.hasSuffix(" " + e) { t.removeLast(e.count + 1); trimmed = true }
        }
        for verb in ["open up ", "open ", "launch ", "switch to "] where t.hasPrefix(verb) {
            return app(String(t.dropFirst(verb.count)), apps)
        }
        for verb in [" 열어줘", " 열어", " 켜줘", " 켜"] where t.hasSuffix(verb) { return app(String(t.dropLast(verb.count)), apps) }

        func key(_ k: String, _ said: String) -> Match { var a = Action(.key); a.text = k; return Match(action: a, said: said) }
        func scroll(_ d: String, _ n: Int) -> Match { var a = Action(.scroll); a.dir = d; a.amount = n; return Match(action: a, said: "Scrolled \(d).") }
        switch t {
        case "scroll down", "scroll": return scroll("down", 6)
        case "scroll up": return scroll("up", 6)
        case "scroll down a bit", "scroll down a little": return scroll("down", 3)
        case "scroll up a bit", "scroll up a little": return scroll("up", 3)
        case "scroll down more", "scroll down a lot", "keep scrolling": return scroll("down", 14)
        case "scroll up more", "scroll up a lot": return scroll("up", 14)
        case "undo", "undo that": return key("cmd+z", "Undone.")
        case "redo", "redo that": return key("cmd+shift+z", "Redone.")
        case "copy", "copy that", "copy this": return key("cmd+c", "Copied.")
        case "select all": return key("cmd+a", "Selected everything.")
        case "minimize", "minimise", "minimize this", "minimize the window": return key("cmd+m", "Minimized.")
        default: break
        }
        guard inBrowser else { return nil }
        switch t {
        case "new tab", "open a new tab", "open new tab": return key("cmd+t", "New tab.")
        case "close tab", "close this tab", "close the tab": return key("cmd+w", "Closed the tab.")
        case "reopen tab", "reopen that tab", "reopen the last tab": return key("cmd+shift+t", "Reopened it.")
        case "go back", "back": return key("cmd+[", "Went back.")
        case "go forward": return key("cmd+]", "Went forward.")
        case "refresh", "reload", "refresh the page", "reload the page", "refresh this page": return key("cmd+r", "Refreshed.")
        case "next tab": return key("ctrl+tab", "Next tab.")
        case "previous tab", "last tab": return key("ctrl+shift+tab", "Previous tab.")
        default: return nil
        }
    }

    private static func app(_ raw: String, _ apps: [String]) -> Match? {
        let want = raw.hasPrefix("the ") ? String(raw.dropFirst(4)) : raw
        guard !want.isEmpty else { return nil }
        let names = apps.map { ($0, Turn.plain($0)) }
        // "chrome" means Google Chrome, but only if nothing else ends the same way.
        let near = names.filter { $0.1.hasSuffix(" " + want) }
        guard let hit = names.first(where: { $0.1 == want })?.0 ?? (near.count == 1 ? near[0].0 : nil) else { return nil }
        var a = Action(.open_app)
        a.name = hit
        return Match(action: a, said: "\(hit) is open.")
    }
}
