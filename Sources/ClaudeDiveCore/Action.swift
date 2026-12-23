import Foundation
import CoreGraphics

/// One thing Claude asks to do on the Mac. Points are in screenshot pixels.
public struct Action: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case click, double_click, right_click, hover, drag, scroll
        case type, key, menu, open_app, open_url, read, zoom, wait, mark, clear_marks
    }
    public var kind: Kind
    public var el: Int?
    public var at: CGPoint?
    public var toEl: Int?
    public var to: CGPoint?
    public var text: String?
    public var name: String?
    public var dir: String?
    public var amount: Int?
    public var shape: String?
    /// zoom: left, top, right, bottom in screenshot pixels.
    public var region: CGRect?
    /// Set by Claude when the action is hard to undo. The app asks the user first.
    public var confirm: String?

    public init(_ kind: Kind) { self.kind = kind }

    public struct ParseError: Error, CustomStringConvertible {
        public let description: String
    }

    public static func parse(_ d: [String: Any]) throws -> Action {
        guard let raw = d["do"] as? String, let kind = Kind(rawValue: raw) else {
            throw ParseError(description: "unknown action \(d["do"] ?? "?")")
        }
        var a = Action(kind)
        a.el = (d["el"] as? NSNumber)?.intValue
        a.toEl = (d["to_el"] as? NSNumber)?.intValue
        a.at = point(d["at"])
        a.to = point(d["to"])
        a.text = d["text"] as? String
        a.name = d["name"] as? String
        a.dir = d["dir"] as? String
        a.amount = (d["amount"] as? NSNumber)?.intValue
        a.shape = d["shape"] as? String
        if let r = d["region"] as? [NSNumber], r.count >= 4 {
            let v = r.map(\.doubleValue)
            a.region = CGRect(x: min(v[0], v[2]), y: min(v[1], v[3]), width: abs(v[2] - v[0]), height: abs(v[3] - v[1]))
        }
        if let c = d["confirm"] as? String, !c.trimmingCharacters(in: .whitespaces).isEmpty { a.confirm = c }

        func need(_ ok: Bool, _ what: String) throws {
            if !ok { throw ParseError(description: "\(raw) needs \(what)") }
        }
        switch kind {
        case .click, .double_click, .right_click, .hover: try need(a.el != nil || a.at != nil, "el or at")
        case .drag: try need((a.el != nil || a.at != nil) && (a.toEl != nil || a.to != nil), "a start and an end")
        case .type: try need(a.text != nil, "text")
        case .key: try need(a.text != nil, "text such as cmd+s")
        case .menu: try need(a.text != nil, "text such as File > Save")
        case .zoom: try need((a.region?.width ?? 0) > 4 && (a.region?.height ?? 0) > 4 || a.el != nil, "a region or el")
        case .open_app: try need(a.name != nil, "name")
        case .open_url: try need(a.text != nil, "text with the address")
        case .mark: try need(a.el != nil || a.at != nil, "el or at")
        case .scroll, .read, .wait, .clear_marks: break
        }
        return a
    }

    private static func point(_ v: Any?) -> CGPoint? {
        guard let p = v as? [NSNumber], p.count >= 2 else { return nil }
        return CGPoint(x: p[0].doubleValue, y: p[1].doubleValue)
    }

    /// Short present-tense caption for the bar.
    public func caption(target: String?) -> String {
        let t = target.flatMap { $0.isEmpty ? nil : " “\($0.prefix(32))”" } ?? ""
        switch kind {
        case .click: return "Clicking\(t)"
        case .double_click: return "Opening\(t)"
        case .right_click: return "Right-clicking\(t)"
        case .hover: return "Pointing at\(t.isEmpty ? " the screen" : t)"
        case .drag: return "Dragging\(t)"
        case .scroll: return "Scrolling \(dir ?? "down")"
        case .type: return "Typing “\((text ?? "").prefix(32))”"
        case .key: return "Pressing \(text ?? "")"
        case .open_app: return "Opening \(name ?? "app")"
        case .open_url: return "Opening \(URL(string: text ?? "")?.host ?? "page")"
        case .menu: return "Choosing \(text ?? "a menu item")"
        case .read: return "Reading the page"
        case .zoom: return "Looking closer"
        case .wait: return "Waiting"
        case .mark: return "Showing you\(t)"
        case .clear_marks: return "Clearing marks"
        }
    }
}

extension Action {
    /// "File > Export As… > PDF" → the parts.
    public static func menuPath(_ s: String) -> [String] {
        s.components(separatedBy: CharacterSet(charactersIn: ">→▸")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

/// Pulls finished objects out of the `actions` array while Claude is still writing
/// it, so the first click lands before the last one has been written.
public struct ActionStream {
    private var bytes: [UInt8] = []
    private var pos = 0
    private var inArray = false, done = false
    private var depth = 0, inString = false, escaped = false, start = 0

    public init() {}

    public mutating func feed(_ chunk: String) -> [[String: Any]] {
        bytes.append(contentsOf: chunk.utf8)
        if done { return [] }
        if !inArray {
            guard let key = Self.find(Array("\"actions\"".utf8), in: bytes),
                  let open = bytes[key...].firstIndex(of: UInt8(ascii: "[")) else { return [] }
            inArray = true
            pos = open + 1
        }
        var out: [[String: Any]] = []
        while pos < bytes.count {
            let c = bytes[pos]
            if inString {
                if escaped { escaped = false }
                else if c == UInt8(ascii: "\\") { escaped = true }
                else if c == UInt8(ascii: "\"") { inString = false }
            } else {
                switch c {
                case UInt8(ascii: "\""): inString = true
                case UInt8(ascii: "{"):
                    if depth == 0 { start = pos }
                    depth += 1
                case UInt8(ascii: "}"):
                    depth -= 1
                    if depth == 0,
                       let o = try? JSONSerialization.jsonObject(with: Data(bytes[start...pos])) as? [String: Any] {
                        out.append(o)
                    }
                case UInt8(ascii: "]") where depth == 0:
                    done = true
                    return out
                default: break
                }
            }
            pos += 1
        }
        return out
    }

    private static func find(_ needle: [UInt8], in hay: [UInt8]) -> Int? {
        guard hay.count >= needle.count else { return nil }
        for i in 0...(hay.count - needle.count) where Array(hay[i..<(i + needle.count)]) == needle {
            return i + needle.count
        }
        return nil
    }
}
