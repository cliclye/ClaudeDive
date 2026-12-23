import CoreGraphics
import Foundation

/// Remembers when each part of the screen last changed, so a video or game that never stops
/// moving doesn't hide the moment a click has taken effect.
public struct Motion {
    public static let cols = 64, rows = 36
    private var last = [Double](repeating: -100, count: cols * rows)
    private var rate = [Double](repeating: 0, count: cols * rows)
    private var ignored = [Bool](repeating: false, count: cols * rows)
    private var size: CGSize

    public init(size: CGSize) { self.size = size }

    private func tiles(_ r: CGRect) -> (ClosedRange<Int>, ClosedRange<Int>)? {
        let c = r.intersection(CGRect(origin: .zero, size: size))
        guard !c.isNull, c.width > 0, c.height > 0 else { return nil }
        let w = size.width / CGFloat(Self.cols), h = size.height / CGFloat(Self.rows)
        return (min(Self.cols - 1, Int(c.minX / w))...min(Self.cols - 1, Int((c.maxX - 0.01) / w)),
                min(Self.rows - 1, Int(c.minY / h))...min(Self.rows - 1, Int((c.maxY - 0.01) / h)))
    }

    /// One frame's changed areas, in frame pixels.
    public mutating func changed(_ rects: [CGRect], at t: Double) {
        for r in rects where r.width > 5 && r.height > 5 {
            guard let (xs, ys) = tiles(r) else { continue }
            for y in ys { for x in xs {
                let i = y * Self.cols + x
                if last[i] == t { continue }
                // Fades over half a second, so only steady motion adds up.
                rate[i] = rate[i] * exp((last[i] - t) / 0.5) + 1
                last[i] = t
            } }
        }
    }

    /// Call just before acting: whatever is already moving steadily is not a result of the action.
    public mutating func ignoreCurrentMotion(at t: Double) {
        for i in ignored.indices { ignored[i] = t - last[i] < 0.4 && rate[i] * exp((last[i] - t) / 0.5) > 2.5 }
    }

    /// Latest meaningful change inside any of the areas (nil means the whole screen).
    public func lastChange(in areas: [CGRect]?) -> Double {
        var newest = -100.0
        func look(_ i: Int) { if !ignored[i] && last[i] > newest { newest = last[i] } }
        guard let areas else { ignored.indices.forEach(look); return newest }
        for a in areas {
            guard let (xs, ys) = tiles(a) else { continue }
            for y in ys { for x in xs { look(y * Self.cols + x) } }
        }
        return newest
    }
}
