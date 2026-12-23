import Foundation

/// What the app knows about where an action would land.
public struct TargetInfo: Sendable {
    public var label: String
    public var role: String
    public var bundleID: String
    public var windowTitle: String
    public var isSecure: Bool
    public var isOwnApp: Bool
    public init(label: String = "", role: String = "", bundleID: String = "", windowTitle: String = "",
                isSecure: Bool = false, isOwnApp: Bool = false) {
        self.label = label; self.role = role; self.bundleID = bundleID
        self.windowTitle = windowTitle; self.isSecure = isSecure; self.isOwnApp = isOwnApp
    }
}

public enum Verdict: Equatable, Sendable {
    case allow
    case ask(String)
    case block(String)
}

/// The app's own safety check. It runs on every action whatever Claude says about it.
public enum Policy {
    static let riskyWords = [
        "send", "delete", "erase", "remove", "discard", "empty trash", "empty bin", "buy", "purchase", "pay",
        "place order", "order now", "checkout", "check out", "subscribe", "transfer", "post", "publish", "tweet",
        "submit", "sign out", "log out", "uninstall", "reset", "format", "confirm", "authorize", "don't save",
        "보내기", "전송", "삭제", "결제", "구매", "주문", "게시", "제출", "로그아웃",
    ]
    static let messaging: Set<String> = [
        "com.apple.MobileSMS", "com.apple.mail", "com.tinyspeck.slackmacgap", "com.hnc.Discord",
        "net.whatsapp.WhatsApp", "ru.keepcoder.Telegram", "org.telegram.desktop", "com.kakao.KakaoTalkMac",
        "com.microsoft.teams2", "com.microsoft.Outlook", "com.facebook.archon", "jp.naver.line.mac",
        "org.whispersystems.signal-desktop",
    ]
    static let shells: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm", "com.apple.ScriptEditor2",
    ]
    static let guardedPanes = ["privacy", "security", "password", "touch id", "users", "login items"]

    public static func isRisky(label: String) -> Bool {
        let l = label.lowercased()
        return riskyWords.contains { w in
            guard let r = l.range(of: w) else { return false }
            if !w.allSatisfy(\.isASCII) { return true }
            // Whole words only, so "Compose" and "Resend later" are not caught by "post" or "send".
            let before = r.lowerBound == l.startIndex ? nil : l[l.index(before: r.lowerBound)]
            let after = r.upperBound == l.endIndex ? nil : l[r.upperBound]
            return !(before?.isLetter ?? false) && !(after?.isLetter ?? false)
        }
    }

    public static func check(_ a: Action, _ t: TargetInfo) -> Verdict {
        if t.isOwnApp { return .block("ClaudeDive can't operate its own controls") }
        if a.kind == .type && t.isSecure {
            return .block("this is a password field; ask the user to fill it in")
        }
        if let c = a.confirm { return .ask(c) }

        let inShell = shells.contains(t.bundleID), inChat = messaging.contains(t.bundleID)
        switch a.kind {
        case .click, .double_click, .drag:
            if t.bundleID == "com.apple.systempreferences",
               guardedPanes.contains(where: { t.windowTitle.lowercased().contains($0) }) {
                return .ask("Change “\(t.label.isEmpty ? "a setting" : t.label)” in \(t.windowTitle)")
            }
            let clickable = ["AXButton", "AXMenuItem", "AXLink", "AXMenuButton", ""].contains(t.role)
            if clickable && t.label.count < 60 && isRisky(label: t.label) { return .ask("Click “\(t.label)”") }
        case .type:
            let text = a.text ?? ""
            if inShell { return .ask("Type into the terminal: \(text.prefix(120))") }
            if inChat && text.contains(where: \.isNewline) { return .ask("Send “\(text.prefix(120))”") }
        case .key:
            let k = normalized(a.text ?? "")
            let enter = k.hasSuffix("return") || k.hasSuffix("enter")
            if enter && inShell { return .ask("Run the command in the terminal") }
            if enter && inChat { return .ask("Send this message") }
            if ["cmd+shift+delete", "alt+cmd+delete", "alt+cmd+shift+delete"].contains(k) {
                return .ask("Permanently delete items")
            }
            if k == "cmd+shift+q" || k == "alt+cmd+shift+q" { return .ask("Log out of this Mac") }
            if k == "cmd+shift+d" && inChat { return .ask("Send this message") }
        case .menu:
            if isRisky(label: Action.menuPath(a.text ?? "").last ?? "") { return .ask("Choose “\(a.text ?? "")” from the menu") }
        case .open_url:
            guard let u = URL(string: a.text ?? ""), let s = u.scheme?.lowercased(),
                  s == "https" || s == "http", u.host != nil else {
                return .block("only http and https addresses can be opened")
            }
        case .open_app:
            if (a.name ?? "").lowercased().contains("claudedive") { return .block("ClaudeDive can't operate itself") }
        default: break
        }
        return .allow
    }

    /// "Shift + Command+Delete" → "cmd+shift+delete" (modifiers sorted, key last).
    public static func normalized(_ combo: String) -> String {
        let parts = combo.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let key = parts.last else { return "" }
        let names = ["command": "cmd", "meta": "cmd", "option": "alt", "opt": "alt", "control": "ctrl"]
        let mods = Set(parts.dropLast().map { names[$0] ?? $0 }).sorted()
        return (mods + [key == "backspace" ? "delete" : key]).joined(separator: "+")
    }
}

public enum ModelChoice: String, CaseIterable, Sendable {
    case auto, haiku, sonnet
    public var title: String { self == .auto ? "Auto" : rawValue.capitalized }
}

/// Haiku for one-step requests, Sonnet for anything that needs judgement. A wrong click costs
/// far more time than Sonnet's extra fraction of a second, so doubt goes to Sonnet.
public enum Router {
    public static let haiku = "claude-haiku-5-5"
    public static let sonnet = "claude-sonnet-5-6"
    static let simple = [
        "open", "launch", "close", "quit", "minimize", "minimise", "scroll", "go back", "go forward", "play", "pause",
        "mute", "unmute", "refresh", "reload", "new tab", "next", "previous", "zoom in", "zoom out", "undo", "redo",
        "copy", "paste", "save", "press", "click", "열어", "닫아", "꺼", "켜",
    ]
    static let joiners = [" and ", " then ", ",", " after ", " with ", " to ", " that ", " for ", " so ", " in my ", " 하고 ", " 다음에 "]

    public static func pick(_ task: String, choice: ModelChoice) -> String {
        switch choice {
        case .haiku: return haiku
        case .sonnet: return sonnet
        case .auto:
            let t = task.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            let short = t.split(separator: " ").count <= 5
            let direct = simple.contains { t.hasPrefix($0 + " ") || t == $0 || t.hasSuffix($0) || t.hasSuffix($0 + "줘") }
            return short && direct && !joiners.contains(where: (" " + t + " ").contains) ? haiku : sonnet
        }
    }
    public static func title(_ id: String) -> String { id.contains("haiku") ? "Haiku" : "Sonnet" }
}
