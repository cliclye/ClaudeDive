import AppKit
import ClaudeDiveCore

/// The user's real screen: live frames plus the accessibility tree, and input events.
@MainActor final class MacDesktop: Desktop {
    let eye = ScreenEye(), hands = Hands(), watcher = UserWatcher()
    let overlay: Overlay
    var releaseKeyFocus: () -> Void = {}
    var barIsBeingUsed: () -> Bool = { false }
    private var elements: [ScreenElement] = []
    private var lastAction = 0.0, acted = false
    private var idleStop: Task<Void, Never>?
    private var woken: Set<pid_t> = []

    init(overlay: Overlay) {
        self.overlay = overlay
        hands.onMove = { [overlay] p in overlay.movePointer(to: p) }
        hands.onPress = { [overlay] p in overlay.ripple(at: p) }
    }

    static var canSee: Bool { CGPreflightScreenCaptureAccess() }
    static var canAct: Bool { AXIsProcessTrusted() }

    var userIsActive: Bool { watcher.isActive || barIsBeingUsed() }
    func userChangedSomething() -> Bool { watcher.takeTouched() }
    private var closeUp: Data?, pageText: String?

    /// Gets the camera running while the user is still typing or talking.
    func preheat() {
        guard Self.canSee, Self.canAct else { return }
        idleStop?.cancel()
        if !eye.isRunning { let d = currentDisplay(); Task { try? await eye.start(d); rest() } } else { rest() }
    }

    func prepare(seeing: Bool) async throws {
        guard Self.canSee else { throw DiveError("ClaudeDive needs Screen Recording. Open Setup to turn it on.") }
        guard Self.canAct else { throw DiveError("ClaudeDive needs Accessibility. Open Setup to turn it on.") }
        idleStop?.cancel()
        watcher.clear()
        guard seeing else { overlay.show(on: currentDisplay()); return }
        try await eye.start(currentDisplay())
        overlay.show(on: eye.displayID)
    }

    private(set) lazy var appNames: [String] = {
        let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]
        let found = dirs.flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }.filter { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) }
        return Array(Set(found + ["Safari", "Finder"]))
    }()
    var isBrowser: Bool {
        let id = front()?.bundleIdentifier ?? ""
        return id == "com.apple.Safari" || id == "org.mozilla.firefox" || Self.chromium.contains(where: id.hasPrefix)
    }

    /// Stops watching the screen soon after the last task.
    func rest() {
        idleStop?.cancel()
        idleStop = Task { [eye, self] in
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled { await eye.stop(); self.releaseWebPages() }
        }
    }

    private func currentDisplay() -> CGDirectDisplayID {
        var id = CGMainDisplayID(), n: UInt32 = 0
        if let pid = front()?.processIdentifier {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.2)
            if let w = AX.element(app, kAXFocusedWindowAttribute), let f = AX.frame(w) {
                CGGetDisplaysWithPoint(CGPoint(x: f.midX, y: f.midY), 1, &id, &n)
                if n == 0 { id = CGMainDisplayID() }
            }
        }
        return id
    }

    private func front() -> NSRunningApplication? { NSWorkspace.shared.frontmostApplication }
    private var bounds: CGRect { CGDisplayBounds(eye.displayID) }
    private var scale: CGFloat { eye.pixels.width / max(1, bounds.width) }

    private func toScreen(_ p: CGPoint) throws -> CGPoint {
        let q = CGPoint(x: bounds.minX + p.x / scale, y: bounds.minY + p.y / scale)
        guard bounds.contains(q) else { throw DiveError("that point is off the screen") }
        return q
    }

    func pretendToAct() { lastAction = ProcessInfo.processInfo.systemUptime; acted = true; eye.ignoreCurrentMotion() }

    func observe(after kinds: [Action.Kind]) async -> Observation {
        var changed = true
        var ahead: (pid: pid_t, areas: [CGRect], scan: Task<(Double, [ScreenElement]), Never>)?
        if !kinds.isEmpty {
            let slow = kinds.contains(.open_app) || kinds.contains(.open_url)
            // Read the controls while the picture settles. If it settles without changing again, they're still right.
            let lead = slow ? 0.4 : 0.05, eye = self.eye
            let start = front()?.processIdentifier ?? 0, area = bounds
            let windows = frameAreas(start)
            ahead = (start, windows, Task.detached {
                try? await Task.sleep(for: .seconds(lead), tolerance: .zero)
                let stamp = eye.lastChange(in: windows)
                return (stamp, AX.scan(start, within: area))
            })
            changed = await eye.settle(since: lastAction, minimum: slow ? 0.4 : 0.06, quiet: slow ? 0.25 : 0.08, limit: slow ? 3 : 1,
                                       expecting: kinds.contains(where: { [.click, .double_click, .right_click, .drag, .key, .type, .menu].contains($0) }) ? 0.45 : 0) { [weak self] in self.map { $0.frameAreas($0.front()?.processIdentifier ?? 0) } }
            acted = false
            // Don't hand Claude a half-loaded page.
            if isBrowser, kinds.contains(where: { [.click, .key, .open_url, .double_click].contains($0) }), let pid = front()?.processIdentifier {
                let end = Date().addingTimeInterval(4)
                while Date() < end, await !Task.detached(operation: { AX.isLoaded(pid) }).value { try? await Task.sleep(for: .milliseconds(80)) }
            }
            if kinds.allSatisfy({ [.mark, .clear_marks, .wait, .hover, .read, .zoom].contains($0) }) { changed = true }
            let d = currentDisplay()
            if d != eye.displayID { ahead = nil; try? await eye.start(d); overlay.show(on: eye.displayID) }
        }
        let app = front(), pid = app?.processIdentifier ?? 0, b = bounds
        // Electron and Chromium apps only build their tree once asked.
        if pid != 0, woken.insert(pid).inserted {
            let e = AXUIElementCreateApplication(pid)
            AXUIElementSetAttributeValue(e, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        if let id = app?.bundleIdentifier, Self.chromium.contains(where: id.hasPrefix) { await wakeWebPage(pid) }
        let eye = self.eye
        let k = scale
        // For apps that told macOS almost nothing last time, read the picture alongside, not afterwards.
        let area = sparse.contains(pid) ? pictureArea(pid) : nil
        async let shot = Task.detached { eye.jpeg() }.value
        let head = ahead
        async let scan = Task.detached {
            if let head, head.pid == pid {
                let (stamp, list) = await head.scan.value
                if stamp == eye.lastChange(in: head.areas) { return list }
            }
            return AX.scan(pid, within: b)
        }.value
        async let early = Task.detached { area.map { eye.recognizeText(in: $0) } }.value
        let (jpeg, found, pictured) = await (shot, scan, early)
        var list = found
        if found.filter({ !$0.label.isEmpty }).count < 25 {
            sparse.insert(pid)
            let read: [(String, CGRect)]
            if let pictured { read = pictured } else { let r = pictureArea(pid); read = await Task.detached { eye.recognizeText(in: r) }.value }
            let seen = read.map { t, r in
                ScreenElement(ref: nil, role: "seen", label: String(t.prefix(60)), frame: CGRect(x: b.minX + r.minX / k, y: b.minY + r.minY / k, width: r.width / k, height: r.height / k))
            }
            list += seen.filter { s in !list.contains { $0.label == s.label && $0.frame.intersects(s.frame) } }.prefix(120)
        } else { sparse.remove(pid) }
        elements = list

        let ax = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(ax, 0.2)
        let title = AX.element(ax, kAXFocusedWindowAttribute).map { AX.string($0, kAXTitleAttribute) } ?? ""
        var s = "app: \(app?.localizedName ?? "none")\nwindow: \(title.prefix(80))\nsize: \(Int(eye.pixels.width))x\(Int(eye.pixels.height))"
        let others = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0 != app }.compactMap(\.localizedName)
        s += "\nalso running: \(others.prefix(15).joined(separator: ", "))\nnow: \(Date().formatted(date: .complete, time: .shortened))"
        let focus = AX.element(ax, kAXFocusedUIElementAttribute)
        for (i, e) in list.enumerated() {
            let c = CGPoint(x: (e.frame.midX - b.minX) * scale, y: (e.frame.midY - b.minY) * scale)
            s += "\n\(focus.flatMap { f in e.ref.map { CFEqual(f, $0) } } == true ? "*" : "")\(i + 1) \(e.role) \"\(e.label)\" \(Int(c.x)),\(Int(c.y))"
        }
        defer { closeUp = nil; pageText = nil }
        var o = Observation(jpeg: jpeg, state: s, changed: changed, closeUp: closeUp)
        o.text = pageText
        return o
    }

    private static let chromium = ["com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser", "com.vivaldi", "org.chromium"]
    private var webPages: Set<pid_t> = []
    private var sparse: Set<pid_t> = []

    /// Every window the app has on screen, including open menus and dialogs, in frame pixels.
    private func frameAreas(_ pid: pid_t) -> [CGRect] {
        let b = bounds, k = scale
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return all.filter { ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid }.compactMap {
            guard let d = $0[kCGWindowBounds as String] as? NSDictionary, let f = CGRect(dictionaryRepresentation: d) else { return nil }
            return CGRect(x: (f.minX - b.minX) * k, y: (f.minY - b.minY) * k, width: f.width * k, height: f.height * k)
        }
    }

    /// The front window, in frame pixels.
    private func pictureArea(_ pid: pid_t) -> CGRect {
        let b = bounds, k = scale
        let f = AX.element(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute).flatMap(AX.frame) ?? b
        return CGRect(x: (f.minX - b.minX) * k, y: (f.minY - b.minY) * k, width: f.width * k, height: f.height * k)
    }

    /// Chromium browsers leave page contents out of the accessibility tree until an assistive app asks.
    private func wakeWebPage(_ pid: pid_t) async {
        guard !webPages.contains(pid), await !Task.detached(operation: { AX.hasWebContent(pid) }).value else { return }
        webPages.insert(pid)
        let e = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(e, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        for _ in 0..<12 {
            if await Task.detached(operation: { AX.hasWebContent(pid) }).value { break }
            try? await Task.sleep(for: .milliseconds(60))
        }
    }
    /// Turns it back off, because it can make window managers sluggish.
    func releaseWebPages() {
        for pid in webPages { AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXEnhancedUserInterface" as CFString, kCFBooleanFalse) }
        webPages = []
    }

    // MARK: Aiming

    private func frame(_ el: Int?, _ at: CGPoint?) throws -> CGRect {
        if let el {
            guard elements.indices.contains(el - 1) else { throw DiveError("no element \(el) in the latest list") }
            let e = elements[el - 1]
            // The window may have moved since the list was made.
            let now = e.ref.flatMap(AX.frame) ?? e.frame
            let f = now.intersection(bounds)
            guard !f.isNull, f.width > 1, f.height > 1 else { throw DiveError("element \(el) is no longer visible") }
            // Keep to the visible part of long rows and scrolled content.
            let visible = f.intersection(e.frame)
            return visible.isNull || visible.isEmpty ? f : visible
        }
        guard let at else { throw DiveError("no target") }
        let p = try toScreen(at)
        return CGRect(x: p.x, y: p.y, width: 0, height: 0)
    }
    private func point(_ el: Int?, _ at: CGPoint?) throws -> CGPoint {
        let f = try frame(el, at)
        return CGPoint(x: f.midX, y: f.midY)
    }

    func target(of a: Action) async -> TargetInfo {
        var t = TargetInfo()
        var e: AXUIElement?
        switch a.kind {
        case .click, .double_click, .right_click, .drag:
            // Ask macOS what is really under the point; don't trust the list or Claude's label.
            if let p = try? point(a.el, a.at) { e = AX.at(p) }
        case .hover, .mark:
            if let el = a.el, elements.indices.contains(el - 1) { t.label = elements[el - 1].label }
            return t
        case .type, .key:
            let pid = front()?.processIdentifier ?? 0
            t.isOwnApp = pid == getpid()
            e = AX.focused(pid)
        case .menu:
            t.bundleID = front()?.bundleIdentifier ?? ""
            return t
        default: break
        }
        let app = e.map { NSRunningApplication(processIdentifier: AX.pid($0)) } ?? front()
        t.bundleID = app?.bundleIdentifier ?? ""
        if let e {
            t.isOwnApp = AX.pid(e) == getpid()
            t.isSecure = AX.isSecure(e)
            // Text inside a button is reported on its own, so step up to the control.
            var c = e
            for _ in 0..<3 where !["AXButton", "AXLink", "AXMenuItem", "AXCheckBox", "AXPopUpButton"].contains(AX.string(c, kAXRoleAttribute)) {
                guard let p = AX.element(c, kAXParentAttribute) else { break }
                c = p
            }
            let role = AX.string(c, kAXRoleAttribute)
            let use = ["AXButton", "AXLink", "AXMenuItem", "AXCheckBox", "AXPopUpButton"].contains(role) ? c : e
            t.role = AX.string(use, kAXRoleAttribute)
            t.label = AX.label(use)
            // Unlabelled by the app: fall back to the words seen in the picture, so "Delete" still asks.
            if let el = a.el, elements.indices.contains(el - 1), elements[el - 1].ref == nil || t.label.isEmpty { t.label = elements[el - 1].label; t.role = "" }
            if let w = AX.element(e, kAXWindowAttribute) { t.windowTitle = AX.string(w, kAXTitleAttribute) }
        }
        return t
    }

    // MARK: Doing

    func perform(_ a: Action) async throws -> String? {
        // Typing must reach the user's app, never our own text field.
        releaseKeyFocus()
        lastAction = ProcessInfo.processInfo.systemUptime
        // Once per batch: later steps would mistake the first one's effects for background motion.
        if !acted { acted = true; eye.ignoreCurrentMotion() }
        switch a.kind {
        case .click: await hands.click(try point(a.el, a.at))
        case .double_click: await hands.click(try point(a.el, a.at), count: 2)
        case .right_click: await hands.click(try point(a.el, a.at), right: true)
        case .hover: await hands.move(to: try point(a.el, a.at))
        case .drag: await hands.drag(try point(a.el, a.at), try point(a.toEl, a.to))
        case .scroll:
            if a.el != nil || a.at != nil { await hands.move(to: try point(a.el, a.at)) }
            else if let pid = front()?.processIdentifier, let w = AX.element(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute), let f = AX.frame(w),
                    let p = CGEvent(source: nil)?.location, !f.contains(p) { await hands.move(to: CGPoint(x: f.midX, y: f.midY)) }
            await hands.scroll(a.dir ?? "down", a.amount ?? 5)
        case .type:
            let text = a.text ?? "", box = front().flatMap { AX.focused($0.processIdentifier) }
            try await hands.type(text) { !self.watcher.isActive }
            return await typedCheck(text, box)
        case .key: try await hands.press(a.text ?? "")
        case .menu: try await chooseMenu(Action.menuPath(a.text ?? ""))
        case .read:
            guard let pid = front()?.processIdentifier else { throw DiveError("no app in front") }
            var t = await Task.detached { AX.text(pid) }.value
            if t.count < 200 { let eye = self.eye; t += await Task.detached { eye.recognizeText().map(\.0).joined(separator: "\n") }.value }
            guard !t.isEmpty else { throw DiveError("no readable text here; use zoom") }
            pageText = t.replacingOccurrences(of: "</", with: "< /")
        case .zoom:
            var r: CGRect
            if let q = a.region { r = CGRect(x: q.minX / scale, y: q.minY / scale, width: q.width / scale, height: q.height / scale) }
            else { r = try frame(a.el, nil).insetBy(dx: -60, dy: -40).offsetBy(dx: -bounds.minX, dy: -bounds.minY) }
            r = r.intersection(CGRect(origin: .zero, size: bounds.size))
            guard !r.isNull, r.width > 4, r.height > 4 else { throw DiveError("that region is off the screen") }
            closeUp = await eye.closeUp(r)
        case .open_app: try await openApp(a.name ?? "")
        case .open_url:
            guard let u = URL(string: a.text ?? "") else { throw DiveError("bad address") }
            NSWorkspace.shared.open(u)
        case .wait: try? await Task.sleep(for: .milliseconds(max(50, min(5000, a.amount ?? 500))))
        case .mark: overlay.mark(try frame(a.el, a.at), shape: a.shape ?? "circle", note: a.text ?? "")
        case .clear_marks: overlay.clearMarks()
        }
        return nil
    }

    /// Reads the field back, because typing with nothing focused fails silently.
    private func typedCheck(_ text: String, _ box: AXUIElement?) async -> String? {
        guard let box else { return nil }
        let role = AX.string(box, kAXRoleAttribute)
        guard ["AXTextField", "AXTextArea", "AXComboBox"].contains(role) else {
            return ["AXButton", "AXWindow", "AXCheckBox", "AXLink", "AXRow", "AXOutline", "AXTable"].contains(role) ? "no text field had focus, so the text may not have gone in" : nil
        }
        func squash(_ s: String) -> String { s.filter { !$0.isWhitespace }.lowercased() }
        let want = squash(String((text.split(separator: "\n").first ?? "").prefix(24)))
        guard !want.isEmpty, !text.contains("\n") else { return nil }
        for _ in 0..<6 {
            guard let now = AX.value(box, kAXValueAttribute) as? String else { return nil }
            if squash(now).contains(want) { return nil }
            try? await Task.sleep(for: .milliseconds(30))
        }
        return "the field doesn't show the typed text"
    }

    /// Picks a menu bar item directly, without hunting for it with the pointer.
    private func chooseMenu(_ path: [String]) async throws {
        guard let pid = front()?.processIdentifier else { throw DiveError("no app in front") }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        guard path.count > 1, var level = AX.element(app, kAXMenuBarAttribute) else { throw DiveError("give a path such as File > Save") }
        func plain(_ s: String) -> String { s.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").trimmingCharacters(in: .whitespaces) }
        for (i, want) in path.enumerated() {
            var items = AX.value(level, kAXChildrenAttribute) as? [AXUIElement] ?? []
            // Each menu title holds one AXMenu, which holds the items.
            if items.count == 1, AX.string(items[0], kAXRoleAttribute) == "AXMenu" { items = AX.value(items[0], kAXChildrenAttribute) as? [AXUIElement] ?? [] }
            let names = items.map { AX.string($0, kAXTitleAttribute) }
            guard let hit = names.firstIndex(where: { plain($0) == plain(want) }) ?? names.firstIndex(where: { !$0.isEmpty && plain($0).hasPrefix(plain(want)) }) else {
                throw DiveError("no “\(want)” there. Choices: \(names.filter { !$0.isEmpty }.prefix(40).joined(separator: ", "))")
            }
            level = items[hit]
            if i == path.count - 1 {
                guard AX.value(level, kAXEnabledAttribute) as? Bool != false else { throw DiveError("“\(names[hit])” is greyed out") }
                // Pressing can block until a dialog closes, so don't wait for it.
                let item = level
                Task.detached { AXUIElementPerformAction(item, kAXPressAction as CFString) }
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
    }

    private func openApp(_ name: String) async throws {
        let want = name.lowercased().replacingOccurrences(of: ".app", with: "")
        let fm = FileManager.default
        var hits: [(Int, URL)] = []
        for dir in ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                    NSHomeDirectory() + "/Applications", "/System/Library/CoreServices", "/System/Cryptexes/App/System/Applications"] {
            for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".app") {
                let path = dir + "/" + f
                let names = [String(f.dropLast(4)), fm.displayName(atPath: path)].map { $0.lowercased().replacingOccurrences(of: ".app", with: "") }
                if names.contains(want) { hits.append((0, URL(fileURLWithPath: path))) }
                else if names.contains(where: { $0.hasSuffix(" " + want) || $0.hasPrefix(want + " ") }) { hits.append((1, URL(fileURLWithPath: path))) }
            }
        }
        guard let url = hits.min(by: { $0.0 < $1.0 })?.1 else { throw DiveError("no app called “\(name)”") }
        let c = NSWorkspace.OpenConfiguration()
        c.activates = true
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: c)
        for _ in 0..<60 where front()?.processIdentifier != app.processIdentifier { try? await Task.sleep(for: .milliseconds(40)) }
    }
}
