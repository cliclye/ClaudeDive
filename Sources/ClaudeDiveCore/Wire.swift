internal import ClaudeDiveFast
import Foundation

/// Writes a message straight into bytes, without building objects or intermediate strings.
public struct Wire {
    public private(set) var data = Data()
    public init(reserve: Int = 4096) { data.reserveCapacity(reserve) }

    /// Ready-made JSON.
    public mutating func raw(_ s: String) { data.append(contentsOf: s.utf8) }

    /// A quoted, escaped JSON string.
    public mutating func string(_ s: String) {
        var s = s
        s.withUTF8 { p in
            guard let base = p.baseAddress, p.count > 0 else { data.append(contentsOf: [0x22, 0x22]); return }
            let start = data.count
            data.count += p.count * 6 + 2
            let n = data.withUnsafeMutableBytes { b -> Int in
                let o = b.bindMemory(to: UInt8.self).baseAddress! + start
                o[0] = 0x22
                let n = dive_escape(base, p.count, o + 1)
                o[n + 1] = 0x22
                return n + 2
            }
            data.count = start + n
        }
    }

    /// Quoted base64.
    public mutating func base64(_ d: Data) {
        let start = data.count
        data.count += (d.count + 2) / 3 * 4 + 2
        data.withUnsafeMutableBytes { b in
            let o = b.bindMemory(to: UInt8.self).baseAddress! + start
            o[0] = 0x22
            let n = d.withUnsafeBytes { p in p.count == 0 ? 0 : dive_base64(p.bindMemory(to: UInt8.self).baseAddress!, p.count, o + 1) }
            o[n + 1] = 0x22
        }
    }
}
