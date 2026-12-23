import AppKit
import Carbon.HIToolbox

enum ActionSpeed: String, CaseIterable {
    case deliberate, balanced, fast
    var travel: Double { self == .deliberate ? 0.45 : self == .balanced ? 0.08 : 0.03 }
    var keyGap: Double { self == .deliberate ? 0.03 : self == .balanced ? 0.004 : 0.002 }
}

/// Moves the pointer and presses keys. Every event carries a tag so the app can tell
/// its own input from the user's.
@MainActor final class Hands {
    static let tag: Int64 = 0x44495645
    private let source = CGEventSource(stateID: .privateState)
    var speed = ActionSpeed.balanced
    var onMove: ((CGPoint) -> Void)?
    var onPress: ((CGPoint) -> Void)?

    private func post(_ e: CGEvent?) {
        e?.setIntegerValueField(.eventSourceUserData, value: Self.tag)
        e?.post(tap: .cghidEventTap)
    }
    private func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    private func mouse(_ t: CGEventType, _ p: CGPoint, _ b: CGMouseButton = .left, clicks: Int64 = 1) {
        let e = CGEvent(mouseEventSource: source, mouseType: t, mouseCursorPosition: p, mouseButton: b)
        if t != .mouseMoved { e?.setIntegerValueField(.mouseEventClickState, value: clicks) }
        post(e)
    }

    func move(to p: CGPoint, dragging: Bool = false) async {
        let from = CGEvent(source: nil)?.location ?? p
        let dist = hypot(p.x - from.x, p.y - from.y)
        let time = dist < 2 ? 0 : speed.travel * min(1, 0.45 + dist / 900)
        let begin = Date()
        while time > 0 {
            let t = min(1, Date().timeIntervalSince(begin) / time)
            let k = 1 - pow(1 - t, 3)
            let q = CGPoint(x: from.x + (p.x - from.x) * k, y: from.y + (p.y - from.y) * k)
            mouse(dragging ? .leftMouseDragged : .mouseMoved, q)
            onMove?(q)
            if t >= 1 { break }
            await pause(0.008)
        }
        mouse(dragging ? .leftMouseDragged : .mouseMoved, p)
        onMove?(p)
    }

    /// Gap between press and release. Shorter than this and some apps miss the click.
    private var hold: Double { speed == .deliberate ? 0.03 : speed == .balanced ? 0.014 : 0.01 }

    func click(_ p: CGPoint, right: Bool = false, count: Int = 1) async {
        await move(to: p)
        await pause(hold)
        onPress?(p)
        for i in 1...count {
            mouse(right ? .rightMouseDown : .leftMouseDown, p, right ? .right : .left, clicks: Int64(i))
            await pause(hold)
            mouse(right ? .rightMouseUp : .leftMouseUp, p, right ? .right : .left, clicks: Int64(i))
            await pause(hold)
        }
    }

    func drag(_ a: CGPoint, _ b: CGPoint) async {
        await move(to: a)
        mouse(.leftMouseDown, a)
        await pause(0.12)
        await move(to: b, dragging: true)
        await pause(0.12)
        mouse(.leftMouseUp, b)
    }

    func scroll(_ dir: String, _ notches: Int) async {
        for _ in 0..<max(1, min(20, notches)) {
            let v: Int32 = dir == "up" ? 90 : dir == "down" ? -90 : 0
            let h: Int32 = dir == "left" ? 90 : dir == "right" ? -90 : 0
            post(CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: v, wheel2: h, wheel3: 0))
            await pause(0.012)
        }
    }

    func type(_ text: String, while ok: () -> Bool) async throws {
        // Input methods such as Korean would rewrite the characters, so use a plain layout meanwhile.
        let restore = Self.useASCIILayout()
        defer { if let restore { TISSelectInputSource(restore) } }
        if restore != nil { await pause(0.05) }
        for (i, line) in text.components(separatedBy: "\n").enumerated() {
            if i > 0 { tap(CGKeyCode(kVK_Return)); await pause(0.02) }
            var rest = Substring(line)
            while !rest.isEmpty {
                guard ok() else { throw DiveError("stopped while typing") }
                let part = rest.prefix(speed == .deliberate ? 1 : 8)
                rest = rest.dropFirst(part.count)
                let u = Array(part.utf16)
                for down in [true, false] {
                    let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                    e?.flags = []
                    e?.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u)
                    post(e)
                }
                await pause(speed.keyGap)
            }
        }
        await pause(0.012)
    }

    private func tap(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            e?.flags = flags
            post(e)
        }
    }

    func press(_ combo: String) async throws {
        for one in combo.split(separator: " ") {
            var flags: CGEventFlags = [], code: CGKeyCode?
            // "cmd++" means command and plus.
            let parts = one.hasSuffix("++") ? one.dropLast(2).split(separator: "+") + ["="] : one.split(separator: "+")
            for p in parts {
                switch p.lowercased() {
                case "cmd", "command", "meta": flags.insert(.maskCommand)
                case "shift": flags.insert(.maskShift)
                case "alt", "option", "opt": flags.insert(.maskAlternate)
                case "ctrl", "control": flags.insert(.maskControl)
                case "fn": flags.insert(.maskSecondaryFn)
                case let k: code = Self.codes[k]
                }
            }
            guard let code else { throw DiveError("unknown key “\(one)”") }
            tap(code, flags)
            await pause(0.03)
        }
    }

    private static func useASCIILayout() -> TISInputSource? {
        guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let ascii = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
        func id(_ s: TISInputSource) -> String {
            TISGetInputSourceProperty(s, kTISPropertyInputSourceID).map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } ?? ""
        }
        guard id(current) != id(ascii) else { return nil }
        TISSelectInputSource(ascii)
        return current
    }

    static let codes: [String: CGKeyCode] = {
        var m: [String: Int] = [
            "return": kVK_Return, "enter": kVK_Return, "tab": kVK_Tab, "space": kVK_Space, "esc": kVK_Escape, "escape": kVK_Escape,
            "delete": kVK_Delete, "backspace": kVK_Delete, "forwarddelete": kVK_ForwardDelete, "left": kVK_LeftArrow,
            "right": kVK_RightArrow, "up": kVK_UpArrow, "down": kVK_DownArrow, "home": kVK_Home, "end": kVK_End,
            "pageup": kVK_PageUp, "pagedown": kVK_PageDown, "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "[": kVK_ANSI_LeftBracket,
            "]": kVK_ANSI_RightBracket, ";": kVK_ANSI_Semicolon, "'": kVK_ANSI_Quote, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period,
            "/": kVK_ANSI_Slash, "\\": kVK_ANSI_Backslash, "`": kVK_ANSI_Grave,
        ]
        let letters = [kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_G, kVK_ANSI_H, kVK_ANSI_I,
                       kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_R,
                       kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U, kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X, kVK_ANSI_Y, kVK_ANSI_Z]
        for (i, c) in "abcdefghijklmnopqrstuvwxyz".enumerated() { m[String(c)] = letters[i] }
        let digits = [kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        for (i, c) in digits.enumerated() { m[String(i)] = c }
        let f = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
        for (i, c) in f.enumerated() { m["f\(i + 1)"] = c }
        return m.mapValues { CGKeyCode($0) }
    }()
}

/// Notices the user's own mouse and keyboard, which always win over Claude's.
/// Uses an event tap: macOS merges mouse moves before they reach ordinary monitors, and the
/// merged ones lose the tag that says they came from this app.
@MainActor final class UserWatcher {
    var onDoubleEscape: (() -> Void)?
    private var tap: CFMachPort?, source: CFRunLoopSource?, local: Any?
    private var lastInput = Date.distantPast, lastEsc = Date.distantPast
    private var travel = 0.0, travelStart = Date.distantPast, lastPoint = CGPoint.zero
    private var touched = false
    private(set) var ownSeen = 0, userSeen = 0
    /// How long after the user's last touch Claude waits before carrying on.
    let grace = 0.8

    var isActive: Bool { Date().timeIntervalSince(lastInput) < grace }
    func clear() { lastInput = .distantPast; travel = 0; touched = false }
    func takeTouched() -> Bool { defer { touched = false }; return touched }

    /// Call again after Accessibility is granted: the tap can only be made then.
    func start() {
        if local == nil {
            local = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                if e.keyCode == 53 { MainActor.assumeIsolated { self?.escape() } }
                return e
            }
        }
        guard tap == nil else { return }
        let kinds: [CGEventType] = [.mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel, .keyDown]
        let mask = kinds.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask, callback: { _, type, e, me in
            let w = Unmanaged<UserWatcher>.fromOpaque(me!).takeUnretainedValue()
            MainActor.assumeIsolated { w.note(type, e) }
            return Unmanaged.passUnretained(e)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else { return }
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    private func note(_ type: CGEventType, _ e: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        if e.getIntegerValueField(.eventSourceUserData) == Hands.tag || e.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid()) {
            ownSeen += 1
            lastPoint = e.location
            return
        }
        userSeen += 1
        let ours = NSApp.windows.contains { $0.isVisible && !$0.ignoresMouseEvents && $0.frame.contains(NSEvent.mouseLocation) }
        switch type {
        case .mouseMoved:
            // A nudged desk isn't an interruption; a real move is.
            if Date().timeIntervalSince(travelStart) > 0.35 { travel = 0; travelStart = Date(); lastPoint = e.location }
            travel += hypot(e.location.x - lastPoint.x, e.location.y - lastPoint.y)
            lastPoint = e.location
            if travel < 60 { return }
        case .keyDown:
            if e.getIntegerValueField(.keyboardEventKeycode) == 53 {
                if NSApp.keyWindow == nil { escape() }
                return
            }
            if NSApp.keyWindow == nil { touched = true }
        default:
            // Clicks on ClaudeDive's own bar don't change the user's screen.
            if !ours { touched = true }
        }
        lastInput = Date()
    }

    private func escape() {
        if Date().timeIntervalSince(lastEsc) < 1 { lastEsc = .distantPast; onDoubleEscape?() } else { lastEsc = Date() }
    }
}
