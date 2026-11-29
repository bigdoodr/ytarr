import Foundation

/// One entry of the download schedule (like SABnzbd's): at `minute` on each of `days`, switch to `action`.
/// The most recent entry at or before now decides what is allowed, until the next one.
public struct ScheduleRule: Codable, Identifiable, Hashable, Sendable {
    public enum Action: String, Codable, Sendable { case pause, limit, unlimited }
    public var id = UUID()
    public var days: [Int]            // Calendar weekdays: 1 = Sunday ... 7 = Saturday
    public var minute: Int            // minutes after midnight, local time
    public var action: Action
    public var limitKBps: Int?        // for .limit

    public init(days: [Int], minute: Int, action: Action, limitKBps: Int? = nil) {
        self.days = days; self.minute = minute; self.action = action; self.limitKBps = limitKBps
    }
}

/// What downloads may do right now.
public struct DownloadPolicy: Sendable, Equatable {
    public var paused: Bool
    public var limitKBps: Int?
    /// Empty when nothing is restricted.
    public var note: String
}

public enum DownloadSchedule {
    private static func key(_ weekday: Int, _ minute: Int) -> Int { (weekday - 1) * 1440 + minute }

    private static func nowKey(_ now: Date, _ cal: Calendar) -> Int {
        let c = cal.dateComponents([.weekday, .hour, .minute], from: now)
        return key(c.weekday ?? 1, (c.hour ?? 0) * 60 + (c.minute ?? 0))
    }

    private static func events(_ rules: [ScheduleRule]) -> [(key: Int, order: Int, rule: ScheduleRule)] {
        var out: [(Int, Int, ScheduleRule)] = []
        for (i, r) in rules.enumerated() {
            for d in r.days where (1...7).contains(d) { out.append((key(d, min(max(r.minute, 0), 1439)), i, r)) }
        }
        return out
    }

    /// The rule in force now: the latest one at or before the current time (wrapping into last week).
    public static func active(_ rules: [ScheduleRule], at now: Date, calendar: Calendar = .current) -> ScheduleRule? {
        let ev = events(rules)
        guard !ev.isEmpty else { return nil }
        let cur = nowKey(now, calendar)
        let past = ev.filter { $0.key <= cur }
        let pool = past.isEmpty ? ev : past
        return pool.max { ($0.key, $0.order) < ($1.key, $1.order) }?.rule
    }

    /// When the schedule next changes what's allowed.
    public static func nextChange(_ rules: [ScheduleRule], after now: Date, calendar: Calendar = .current) -> Date? {
        let ev = events(rules)
        guard !ev.isEmpty else { return nil }
        let cur = nowKey(now, calendar)
        let future = ev.filter { $0.key > cur }.map(\.key)
        let target = future.min() ?? (ev.map(\.key).min()! + 7 * 1440)
        let startOfMinute = calendar.date(bySetting: .second, value: 0, of: now) ?? now
        return calendar.date(byAdding: .minute, value: target - cur, to: startOfMinute)
    }

    public static func rateText(_ kbps: Int) -> String {
        kbps >= 1000 ? String(format: "%g MB/s", Double(kbps) / 1000) : "\(kbps) KB/s"
    }

    private static func clock(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "EEE h:mm a"; return f.string(from: d)
    }

    /// Combines the quick toggles (pause / temporary limit), the schedule and the standing speed limit.
    /// `scheduleIgnoredUntil` is set by "Resume now" so a scheduled pause can be overridden until the schedule next changes.
    public static func evaluate(settings: Settings, manualPauseUntil: Date?, tempLimit: (kbps: Int, until: Date)?,
                                scheduleIgnoredUntil: Date?, now: Date, calendar: Calendar = .current) -> DownloadPolicy {
        let rules = settings.schedule ?? []
        let useSchedule = !(scheduleIgnoredUntil.map { $0 > now } ?? false)
        let rule = useSchedule ? active(rules, at: now, calendar: calendar) : nil

        if let m = manualPauseUntil, m > now {
            return DownloadPolicy(paused: true, limitKBps: nil,
                                  note: m == .distantFuture ? "Downloads paused until you resume" : "Downloads paused until \(clock(m))")
        }
        if let r = rule, r.action == .pause {
            let until = nextChange(rules, after: now, calendar: calendar).map { " until \(clock($0))" } ?? ""
            return DownloadPolicy(paused: true, limitKBps: nil, note: "Downloads paused by schedule" + until)
        }
        if let t = tempLimit, t.until > now {
            let until = t.until == .distantFuture ? "" : " until \(clock(t.until))"
            return DownloadPolicy(paused: false, limitKBps: t.kbps, note: "Limited to \(rateText(t.kbps))" + until)
        }
        if let r = rule, r.action == .limit, let k = r.limitKBps, k > 0 {
            return DownloadPolicy(paused: false, limitKBps: k, note: "Limited to \(rateText(k)) by schedule")
        }
        if let r = rule, r.action == .unlimited { return DownloadPolicy(paused: false, limitKBps: nil, note: "") }
        if let g = settings.speedLimitKBps, g > 0 {
            return DownloadPolicy(paused: false, limitKBps: g, note: "Limited to \(rateText(g))")
        }
        return DownloadPolicy(paused: false, limitKBps: nil, note: "")
    }
}
