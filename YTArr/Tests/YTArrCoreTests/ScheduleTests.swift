import XCTest
@testable import YTArrCore

final class ScheduleTests: XCTestCase {
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private func date(_ s: String) -> Date {   // "2026-11-30 12:00" (Monday)
        let f = DateFormatter(); f.calendar = cal; f.timeZone = cal.timeZone; f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"; return f.date(from: s)!
    }
    private let weekdays = [2, 3, 4, 5, 6]

    func testLatestEntryWins() {
        let rules = [ScheduleRule(days: weekdays, minute: 8 * 60, action: .pause),
                     ScheduleRule(days: weekdays, minute: 18 * 60, action: .unlimited)]
        XCTAssertEqual(DownloadSchedule.active(rules, at: date("2026-11-30 12:00"), calendar: cal)?.action, .pause)
        XCTAssertEqual(DownloadSchedule.active(rules, at: date("2026-11-30 19:00"), calendar: cal)?.action, .unlimited)
        // Monday 07:00 is still in force from Friday evening; the weekend too.
        XCTAssertEqual(DownloadSchedule.active(rules, at: date("2026-11-30 07:00"), calendar: cal)?.action, .unlimited)
        XCTAssertEqual(DownloadSchedule.active(rules, at: date("2026-11-29 12:00"), calendar: cal)?.action, .unlimited)
        XCTAssertNil(DownloadSchedule.active([], at: Date(), calendar: cal))
    }

    func testNextChange() {
        let rules = [ScheduleRule(days: weekdays, minute: 8 * 60, action: .pause),
                     ScheduleRule(days: weekdays, minute: 18 * 60, action: .unlimited)]
        XCTAssertEqual(DownloadSchedule.nextChange(rules, after: date("2026-11-30 12:00"), calendar: cal), date("2026-11-30 18:00"))
        XCTAssertEqual(DownloadSchedule.nextChange(rules, after: date("2026-12-04 19:00"), calendar: cal), date("2026-12-07 08:00"))
    }

    func testPolicyCombinesToggleScheduleAndLimit() {
        var s = Settings()
        s.schedule = [ScheduleRule(days: weekdays, minute: 8 * 60, action: .pause),
                      ScheduleRule(days: weekdays, minute: 18 * 60, action: .limit, limitKBps: 500)]
        s.speedLimitKBps = 2000
        let noon = date("2026-11-30 12:00"), evening = date("2026-11-30 19:00")
        func eval(_ now: Date, pause: Date? = nil, temp: (kbps: Int, until: Date)? = nil, ignore: Date? = nil) -> DownloadPolicy {
            DownloadSchedule.evaluate(settings: s, manualPauseUntil: pause, tempLimit: temp, scheduleIgnoredUntil: ignore, now: now, calendar: cal)
        }
        XCTAssertTrue(eval(noon).paused)                                             // scheduled pause
        XCTAssertFalse(eval(noon, ignore: date("2026-11-30 18:00")).paused)          // "Resume now" overrides it
        XCTAssertEqual(eval(noon, ignore: date("2026-11-30 18:00")).limitKBps, 2000) // standing limit still applies
        XCTAssertEqual(eval(evening).limitKBps, 500)                                 // scheduled limit beats the standing one
        XCTAssertEqual(eval(evening, temp: (100, date("2026-11-30 20:00"))).limitKBps, 100)
        XCTAssertEqual(eval(evening, temp: (100, date("2026-11-30 18:30"))).limitKBps, 500)   // expired
        XCTAssertTrue(eval(evening, pause: .distantFuture).paused)
        XCTAssertFalse(eval(evening, pause: date("2026-11-30 18:30")).paused)       // quick pause ended
        s.schedule = nil
        XCTAssertEqual(eval(noon).limitKBps, 2000)
        XCTAssertFalse(eval(noon).paused)
    }

    func testRateLimitArg() {
        let p = Profile.builtins[0]
        var s = Source(name: "n", url: "https://www.youtube.com/@Example", profileID: p.id)
        s.kind = .channel
        let a = ArgBuilder.downloadArgs(source: s, profile: p, settings: Settings(), archive: nil,
                                        destination: URL(fileURLWithPath: "/tmp/d"), ffmpegDir: nil, rateLimitKBps: 1500)
        XCTAssertEqual(a[a.firstIndex(of: "--limit-rate")! + 1], "1500K")
        let b = ArgBuilder.downloadArgs(source: s, profile: p, settings: Settings(), archive: nil,
                                        destination: URL(fileURLWithPath: "/tmp/d"), ffmpegDir: nil)
        XCTAssertFalse(b.contains("--limit-rate"))
    }
}
