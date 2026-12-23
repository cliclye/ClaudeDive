import Foundation

/// Decides when the user has finished talking.
public enum Turn {
    static let dangling: Set<String> = [
        "and", "then", "to", "the", "a", "an", "in", "on", "with", "for", "of", "or", "but", "so", "at", "from", "into",
        "my", "your", "this", "that", "is", "if", "because", "like", "called", "named", "saying", "says", "um", "uh", "please",
        "그리고", "그런데", "하고", "음", "어", "저기", "그",
    ]
    static let noise: Set<String> = ["um", "uh", "hmm", "mm", "mhm", "ah", "oh", "er", "음", "어", "흠"]
    public static let stopWords: Set<String> = ["stop", "stop it", "stop stop", "cancel", "never mind", "nevermind", "멈춰", "그만", "정지"]

    public static func words(_ s: String) -> [String] {
        s.lowercased().split(whereSeparator: { $0.isWhitespace || (",.?!…".contains($0)) }).map(String.init)
    }
    public static func plain(_ s: String) -> String { words(s).joined(separator: " ") }

    /// Seconds of quiet to wait for, given what has been heard so far.
    public static func pause(after text: String) -> Double {
        let w = words(text)
        guard let last = w.last else { return 1 }
        if stopWords.contains(w.joined(separator: " ")) { return 0.15 }
        if dangling.contains(last) || text.hasSuffix(",") { return 1.6 }
        return w.count <= 2 ? 0.7 : 0.5
    }
    /// Coughs and filler aren't requests.
    public static func isWorthSending(_ text: String) -> Bool { words(text).contains { !noise.contains($0) } }
}

/// Learns the room's background level and reports whether someone is talking.
public struct SpeechGate {
    private var floor: Float = 0.004
    public private(set) var lastLoud: Double = -10
    public init() {}
    public mutating func feed(rms: Float, at t: Double) {
        // Fall to quiet quickly, rise to steady noise (fans, traffic) slowly.
        floor += (rms - floor) * (rms < floor ? 0.25 : 0.006)
        floor = max(0.0008, min(0.03, floor))
        if rms > max(0.004, floor * 2.6) { lastLoud = t }
    }
}
