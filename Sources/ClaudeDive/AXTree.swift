import AppKit
import ApplicationServices

/// Something on screen that can be read or used, from the macOS accessibility tree.
struct ScreenElement {
    var ref: AXUIElement? // nil when it was recognized in the picture
    var role: String
    var label: String
    var frame: CGRect // global, top-left origin
}

enum AX {
    /// The limit set on an app doesn't reach the elements inside it, so one stuck app could hold a step
    /// up for seconds. Setting it system-wide covers everything this app asks.
    static func limitWaiting() { AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.2) }

    static func value(_ e: AXUIElement, _ a: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil
    }
    static func string(_ e: AXUIElement, _ a: String) -> String { value(e, a) as? String ?? "" }
    static func element(_ e: AXUIElement, _ a: String) -> AXUIElement? {
        guard let v = value(e, a), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    static func frame(_ e: AXUIElement) -> CGRect? {
        guard let p = value(e, kAXPositionAttribute), let s = value(e, kAXSizeAttribute) else { return nil }
        return rect(p, s)
    }
    static func rect(_ p: CFTypeRef, _ s: CFTypeRef) -> CGRect? {
        guard CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &pt), AXValueGetValue(s as! AXValue, .cgSize, &sz) else { return nil }
        return CGRect(origin: pt, size: sz)
    }
    static func pid(_ e: AXUIElement) -> pid_t { var p: pid_t = 0; AXUIElementGetPid(e, &p); return p }

    static func at(_ p: CGPoint) -> AXUIElement? {
        let sys = AXUIElementCreateSystemWide()
        var e: AXUIElement?
        return AXUIElementCopyElementAtPosition(sys, Float(p.x), Float(p.y), &e) == .success ? e : nil
    }

    static func focused(_ pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        return element(app, kAXFocusedUIElementAttribute)
    }

    static func isSecure(_ e: AXUIElement) -> Bool { string(e, kAXSubroleAttribute) == kAXSecureTextFieldSubrole }

    /// Best human name for an element: its own title, or the text inside it.
    static func label(_ e: AXUIElement) -> String {
        for a in [kAXTitleAttribute, kAXDescriptionAttribute] {
            let s = string(e, a)
            if !s.isEmpty { return s }
        }
        if isSecure(e) { return "" }
        for c in (value(e, kAXChildrenAttribute) as? [AXUIElement] ?? []).prefix(4) {
            let s = string(c, kAXValueAttribute) + string(c, kAXTitleAttribute)
            if !s.isEmpty { return s }
        }
        return string(e, kAXHelpAttribute)
    }

    static let shown: [String: String] = [
        "AXButton": "button", "AXTextField": "textfield", "AXTextArea": "textarea", "AXCheckBox": "checkbox",
        "AXRadioButton": "radio", "AXPopUpButton": "popup", "AXMenuButton": "menubutton", "AXLink": "link",
        "AXMenuItem": "menuitem", "AXMenuBarItem": "menu", "AXSlider": "slider", "AXComboBox": "combobox",
        "AXDisclosureTriangle": "disclosure", "AXCell": "cell", "AXRow": "row", "AXHeading": "heading",
        "AXStaticText": "text", "AXImage": "image", "AXSwitch": "switch", "AXDockItem": "dock",
    ]
    private static let attributes = [
        kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXPositionAttribute,
        kAXSizeAttribute, kAXChildrenAttribute, kAXSubroleAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute,
        kAXEnabledAttribute,
    ] as CFArray

    static func hasWebContent(_ pid: pid_t) -> Bool {
        guard let w = webArea(pid) else { return false }
        return !(value(w, kAXChildrenAttribute) as? [AXUIElement] ?? []).isEmpty
    }
    /// False only while a page says it is still loading.
    static func isLoaded(_ pid: pid_t) -> Bool { webArea(pid).flatMap { value($0, "AXLoaded") as? Bool } ?? true }

    static func webArea(_ pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        guard let w = element(app, kAXFocusedWindowAttribute) else { return nil }
        var queue = [w], n = 0
        let end = Date().addingTimeInterval(0.25)
        while !queue.isEmpty, n < 250, Date() < end {
            let e = queue.removeFirst(); n += 1
            let kids = value(e, kAXChildrenAttribute) as? [AXUIElement] ?? []
            if string(e, kAXRoleAttribute) == "AXWebArea" { return e }
            queue += kids
        }
        return nil
    }

    /// All text in the page or front window, including what is scrolled out of view.
    static func text(_ pid: pid_t, limit: Int = 14_000, budget: Double = 1.2) -> String {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        guard let root = webArea(pid) ?? element(app, kAXFocusedWindowAttribute) else { return "" }
        let end = Date().addingTimeInterval(budget)
        var out = "", last = ""
        func walk(_ e: AXUIElement, _ depth: Int) {
            guard out.count < limit, depth < 80, Date() < end else { return }
            let role = string(e, kAXRoleAttribute)
            if role == "AXTextField" && isSecure(e) { return }
            if ["AXStaticText", "AXTextArea", "AXTextField", "AXHeading"].contains(role) {
                let s = string(e, kAXValueAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { if s != last { out += s + "\n"; last = s }; return }
            }
            for c in value(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] { walk(c, depth + 1) }
        }
        walk(root, 0)
        return String(out.prefix(limit)) + (out.count >= limit || Date() >= end ? "\n[cut off here; there may be more]" : "")
    }

    /// Walks the front window and any open menu within a small time budget.
    static func scan(_ pid: pid_t, within bounds: CGRect, limit: Int = 150, budget: Double = 0.3) -> [ScreenElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        let end = Date().addingTimeInterval(budget)
        var found: [ScreenElement] = [], texts: [ScreenElement] = [], visited = 0

        func walk(_ e: AXUIElement, _ clip: CGRect, _ depth: Int, _ insideControl: Bool) {
            guard found.count < limit, visited < 1500, depth < 45, Date() < end else { return }
            visited += 1
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(e, attributes, AXCopyMultipleAttributeOptions(), &raw) == .success,
                  let v = raw as? [CFTypeRef], v.count == 11 else { return }
            let role = v[0] as? String ?? ""
            let f = rect(v[4], v[5])
            var inner = clip
            if let f, f.width > 0, f.height > 0 {
                inner = f.intersection(clip)
                if inner.isNull || inner.width < 3 || inner.height < 3 { return }
            }
            var control = insideControl
            if let name = shown[role], let f, f.width > 3, f.height > 3, f.width < bounds.width * 0.95 || role != "AXImage" {
                let secure = v[7] as? String == kAXSecureTextFieldSubrole as String
                var label = [v[1], v[2], v[8], v[9]].compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
                if !secure, let s = v[3] as? String, !s.isEmpty { label = label.isEmpty || role == "AXStaticText" ? s : "\(label): \(s)" }
                else if ["AXCheckBox", "AXSwitch", "AXRadioButton"].contains(role), let n = v[3] as? NSNumber { label += n.boolValue ? " (on)" : " (off)" }
                if secure { label += " (password)" }
                if (v[10] as? Bool) == false { label += " (disabled)" }
                label = label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                let item = ScreenElement(ref: e, role: name, label: String(label.prefix(60)), frame: inner)
                switch role {
                case "AXStaticText", "AXHeading": if !insideControl && !label.isEmpty { texts.append(item) }
                case "AXCell", "AXRow", "AXImage": if !label.isEmpty { found.append(item) }
                default:
                    found.append(item)
                    control = true
                    // A button with no name usually has its text inside.
                    if label.isEmpty { found[found.count - 1].label = String(AX.label(e).prefix(60)) }
                }
            }
            for c in v[6] as? [AXUIElement] ?? [] { walk(c, inner, depth + 1, control) }
        }

        // An open menu sits on top of everything, so list it first.
        if let bar = element(app, kAXMenuBarAttribute) {
            for item in value(bar, kAXChildrenAttribute) as? [AXUIElement] ?? []
            where (value(item, kAXSelectedAttribute) as? Bool) == true { walk(item, bounds, 0, false) }
        }
        if let w = element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute) { walk(w, bounds, 0, false) }
        let room = max(20, min(70, limit + 30 - found.count))
        return found + texts.prefix(room)
    }
}
