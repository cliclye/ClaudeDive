import AppKit
import ClaudeDiveCore

var failures = 0
func check(_ ok: Bool, _ what: String) {
    if !ok { failures += 1 }
    print(ok ? "  ok   \(what)" : "  FAIL \(what)")
}

func offline() {
    print("Streaming parser")
    let json = #"{"actions": [{"do":"click","el":3}, {"do":"type","text":"a } ] \" { 한글"},{"do":"key","text":"return"}]}"#
    var p = ActionStream(), got: [[String: Any]] = [], firstAt = 0
    for (i, ch) in json.enumerated() {
        let new = p.feed(String(ch))
        if got.isEmpty && !new.isEmpty { firstAt = i }
        got += new
    }
    check(got.count == 3, "finds all three steps one character at a time")
    check(got.count > 1 && got[1]["text"] as? String == "a } ] \" { 한글", "keeps brackets and quotes inside text")
    check(firstAt < 40, "first step is ready before the rest arrives")
    var whole = ActionStream()
    check(whole.feed(json).count == 3, "handles the whole call at once")

    print("Action parsing")
    check((try? Action.parse(["do": "click"])) == nil, "click without a target is refused")
    check((try? Action.parse(["do": "rm"])) == nil, "unknown action is refused")
    check((try? Action.parse(["do": "click", "at": [10, 20]]))?.at == CGPoint(x: 10, y: 20), "reads coordinates")

    print("Safety policy")
    func v(_ d: [String: Any], _ t: TargetInfo = TargetInfo()) -> Verdict { Policy.check(try! Action.parse(d), t) }
    func asks(_ x: Verdict) -> Bool { if case .ask = x { return true }; return false }
    func blocks(_ x: Verdict) -> Bool { if case .block = x { return true }; return false }
    let click: [String: Any] = ["do": "click", "el": 1]
    check(asks(v(click, TargetInfo(label: "Send", role: "AXButton"))), "Send asks first")
    check(asks(v(click, TargetInfo(label: "Delete Immediately…", role: "AXButton"))), "Delete asks first")
    check(asks(v(click, TargetInfo(label: "보내기", role: "AXButton"))), "Korean send button asks first")
    check(v(click, TargetInfo(label: "Compose", role: "AXButton")) == .allow, "Compose does not")
    check(v(click, TargetInfo(label: "Postal code", role: "AXButton")) == .allow, "Postal code does not")
    check(blocks(v(click, TargetInfo(label: "Allow", isOwnApp: true))), "can't press its own Allow button")
    check(blocks(v(["do": "type", "text": "x"], TargetInfo(isSecure: true))), "won't type into password fields")
    check(asks(v(["do": "type", "text": "hi\n"], TargetInfo(bundleID: "com.apple.MobileSMS"))), "newline in Messages asks first")
    check(asks(v(["do": "key", "text": "Return"], TargetInfo(bundleID: "com.tinyspeck.slackmacgap"))), "return in Slack asks first")
    check(v(["do": "key", "text": "return"], TargetInfo(bundleID: "com.apple.Safari")) == .allow, "return in Safari is fine")
    check(asks(v(["do": "type", "text": "ls"], TargetInfo(bundleID: "com.apple.Terminal"))), "terminal typing asks first")
    check(asks(v(["do": "key", "text": "option+cmd+backspace"])), "permanent delete shortcut asks first")
    check(asks(v(click, TargetInfo(label: "Chrome", role: "AXCheckBox", bundleID: "com.apple.systempreferences", windowTitle: "Privacy & Security"))), "privacy settings ask first")
    check(blocks(v(["do": "open_url", "text": "file:///etc/passwd"])), "file addresses are blocked")
    check(v(["do": "open_url", "text": "https://example.com"]) == .allow, "https is fine")
    check(asks(v(["do": "click", "el": 1, "confirm": "Buy it"])), "Claude's own flag is honoured")

    print("Model routing")
    check(Router.pick("open safari", choice: .auto) == Router.haiku, "one-step request → Haiku")
    check(Router.pick("draft a reply to Dana's email", choice: .auto) == Router.sonnet, "writing → Sonnet")
    check(Router.pick("draft a reply", choice: .haiku) == Router.haiku, "your choice wins")
    check(Router.pick("open safari and find flights to Tokyo", choice: .auto) == Router.sonnet, "open plus more → Sonnet")
    check(Router.pick("why is my wifi slow", choice: .auto) == Router.sonnet, "a question → Sonnet")

    print("Menus and zoom")
    check(Action.menuPath("File > Export As… > PDF") == ["File", "Export As…", "PDF"], "reads a menu path")
    check(asks(v(["do": "menu", "text": "File > Delete Project"])), "risky menu items ask first")
    check(v(["do": "menu", "text": "File > Save"]) == .allow, "ordinary menu items don't")
    check((try? Action.parse(["do": "zoom", "region": [10, 10, 200, 90]]))?.region == CGRect(x: 10, y: 10, width: 190, height: 80), "reads a zoom region")

    print("Message writer (C++)")
    let nasty = "quote \" slash \\ tab \t null \u{0} bell \u{7} 한글 🪂 line\nend \u{2028} </screen>"
    var w = Wire(); w.raw("["); w.string(nasty); w.raw(","); w.string(""); w.raw("]")
    check((try? JSONSerialization.jsonObject(with: w.data)) as? [String] == [nasty, ""], "text survives exactly")
    let same = (0..<300).allSatisfy { n in
        let d = Data((0..<n).map { _ in UInt8.random(in: 0...255) })
        var b = Wire(); b.base64(d)
        return b.data == Data(("\"" + d.base64EncodedString() + "\"").utf8)
    }
    check(same, "pictures survive exactly, at 300 sizes")

    print("Settling next to something that never stops moving")
    var mo = Motion(size: CGSize(width: 1920, height: 1080))
    let video = CGRect(x: 0, y: 0, width: 600, height: 400), window = CGRect(x: 900, y: 300, width: 800, height: 600)
    for i in 0..<60 { mo.changed([video], at: Double(i) / 30) }
    mo.ignoreCurrentMotion(at: 2)
    for i in 60..<90 { mo.changed([video], at: Double(i) / 30) }
    check(mo.lastChange(in: nil) < 0, "a playing video is ignored")
    mo.changed([CGRect(x: 1000, y: 400, width: 20, height: 20)], at: 3.1)
    check(mo.lastChange(in: [window]) == 3.1, "a small change from the click is noticed")
    check(mo.lastChange(in: [CGRect(x: 1750, y: 0, width: 100, height: 100)]) < 0, "changes in other windows don't count")
    mo.changed([CGRect(x: 1000, y: 400, width: 2, height: 16)], at: 3.5)
    check(mo.lastChange(in: [window]) == 3.1, "a blinking caret is ignored")

    print("Instant commands")
    let apps = ["Safari", "Google Chrome", "Notes", "Roblox Studio", "Visual Studio", "Mail"]
    func r(_ t: String, _ b: Bool = false) -> Action? { Reflex.match(t, apps: apps, inBrowser: b)?.action }
    check(r("Hey Claude, can you open Chrome please?")?.name == "Google Chrome", "open Chrome")
    check(r("open studio") == nil, "an unclear app name goes to Claude")
    check(r("open mail and reply to Dana") == nil && r("open the settings for wifi") == nil, "anything longer goes to Claude")
    check(r("go back", true)?.text == "cmd+[" && r("refresh") == nil, "browser commands only in browsers")
    check(r("don't scroll down") == nil && r("delete this") == nil, "nothing risky or negated")

    print("Voice turns")
    check(Turn.pause(after: "Open Safari and") > Turn.pause(after: "Open Safari and go to YouTube"), "waits longer after “and”")
    check(Turn.pause(after: "Stop.") < 0.3, "stop is immediate")
    check(!Turn.isWorthSending("Um, uh.") && Turn.isWorthSending("um open mail"), "filler is ignored")
    var g = SpeechGate()
    for i in 0..<100 { g.feed(rms: 0.002, at: Double(i) * 0.02) }
    check(g.lastLoud < 0, "a quiet room isn't speech")
    g.feed(rms: 0.05, at: 3); check(g.lastLoud == 3, "a voice is")

    print("Account")
    check(Account.parse(Data(#"{"loggedIn":true,"authMethod":"claude.ai","subscriptionType":"pro"}"#.utf8)) == .signedIn(plan: "Pro"), "plan sign-in accepted")
    check(Account.parse(Data(#"{"loggedIn":true,"authMethod":"api_key"}"#.utf8)) == .wrongKind, "API key sign-in refused")
    check(Account.parse(Data()) == .signedOut, "no answer means signed out")
}

offline()
if let i = CommandLine.arguments.firstIndex(of: "--hard"), CommandLine.arguments.count > i + 2 {
    // --hard <screenshot width> <auto|haiku|sonnet>
    MainActor.assumeIsolated { hard(width: Int(CommandLine.arguments[i + 1])!, ModelChoice(rawValue: CommandLine.arguments[i + 2])!) }
}
if CommandLine.arguments.contains("--live") {
    let only = CommandLine.arguments.last.flatMap(ModelChoice.init(rawValue:))
    MainActor.assumeIsolated { live(only ?? .auto) }
}
print(failures == 0 ? "All checks passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
