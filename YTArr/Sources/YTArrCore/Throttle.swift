import Foundation

/// Reads yt-dlp's output for the two things that need different handling: YouTube limiting this connection
/// (stop and wait), and a video that can't be had without an account or at all (skip it and carry on).
enum Throttle {
    /// YouTube is limiting us, with how long to back off the first time (it says rate limits last up to an hour).
    static func reason(_ line: String) -> (reason: String, minutes: Int)? {
        let l = line.lowercased()
        if l.contains("rate-limited by youtube") { return ("YouTube is rate-limiting this connection", 60) }
        // "Sign in to confirm your age" is about one video, not about us, so both halves have to match.
        if l.contains("sign in to confirm"), l.contains("not a bot") { return ("YouTube asked to confirm you're not a bot", 30) }
        return nil
    }

    /// The longest a repeated stop waits.
    static let maxMinutes = 240

    /// Each stop in a row waits twice as long as the one before: 30, 60, 120, then 240 minutes for a bot check.
    static func pauseMinutes(first: Int, stopsInARow: Int) -> Int {
        let doublings = min(max(stopsInARow - 1, 0), 8)
        return min(first << doublings, max(first, maxMinutes))
    }

    /// Why a video can't be fetched however often we try, from yt-dlp's error line ("ERROR: [youtube] <id>: ...").
    /// Nil for anything else, including failures that may pass (a rate limit, a network error, "try again later").
    /// A plain "Video unavailable" can pass too, unless the video is also listed without a title (`untitled`).
    static func unavailable(_ line: String, untitled: Bool = false) -> (id: String, why: String)? {
        guard line.hasPrefix("ERROR:"), reason(line) == nil,
              let m = line.firstMatch(of: #/^ERROR: \[[^\]]+\] ([^\s:]+): (.+)/#) else { return nil }
        let l = m.2.lowercased()
        let kinds: [(String, String)] = [
            ("confirm your age", "age-restricted"),
            ("private video", "private"), ("video is private", "private"),
            ("members-only", "members only"), ("join this channel", "members only"),
            ("has been removed", "removed"), ("has been terminated", "removed"),
        ]
        if let why = kinds.first(where: { l.contains($0.0) })?.1 { return (String(m.1), why) }
        let gone = untitled && !l.contains("try again") && ["video unavailable", "video is unavailable", "video is not available"].contains { l.contains($0) }
        return gone ? (String(m.1), "unavailable") : nil
    }

    /// Every such video in a run's output, by id.
    static func unavailable(in lines: [String], untitled: Bool = false) -> [String: String] {
        var out: [String: String] = [:]
        for l in lines { if let u = unavailable(l, untitled: untitled) { out[u.id] = u.why } }
        return out
    }

    /// "2 age-restricted, 1 private"
    static func summary(_ skipped: [String: String]) -> String {
        var counts: [String: Int] = [:]
        for why in skipped.values { counts[why, default: 0] += 1 }
        let order = counts.keys.sorted { a, b in
            let x = counts[a] ?? 0, y = counts[b] ?? 0
            return x != y ? x > y : a < b
        }
        return order.map { "\(counts[$0] ?? 0) \($0)" }.joined(separator: ", ")
    }
}
