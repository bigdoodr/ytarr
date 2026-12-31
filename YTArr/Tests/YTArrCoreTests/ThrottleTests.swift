import Testing
@testable import YTArrCore

struct ThrottleTests {
    private let age = "ERROR: [youtube] eb-C-LnwccI: Sign in to confirm your age. This video may be inappropriate for some users. Use --cookies-from-browser or --cookies for the authentication."
    private let bot = "ERROR: [youtube] dKyI1S-XEyw: Sign in to confirm you\u{2019}re not a bot. This helps protect our community. Use --cookies-from-browser or --cookies for the authentication."
    private let hidden = "ERROR: [youtube] WtmXGpQA4yM: Private video. If the owner of this video has granted you access, please sign in. Use --cookies-from-browser or --cookies for the authentication."

    @Test func onlyRealBlocksPause() {
        #expect(Throttle.reason(bot)?.minutes == 30)
        #expect(Throttle.reason(age) == nil)
        #expect(Throttle.reason(hidden) == nil)
        #expect(Throttle.reason("[download] Destination: I'm not a bot.mp4") == nil)
    }

    @Test func videosThatNeedAnAccountAreSkipped() {
        #expect(Throttle.unavailable(age)?.id == "eb-C-LnwccI")
        #expect(Throttle.unavailable(age)?.why == "age-restricted")
        #expect(Throttle.unavailable(hidden)?.why == "private")
        #expect(Throttle.unavailable("ERROR: [youtube] abc: Join this channel to get access to members-only content like this video, and other exclusive perks.")?.why == "members only")
        #expect(Throttle.unavailable("ERROR: [youtube] abc: Video unavailable. This video has been removed by the uploader")?.why == "removed")
        // These can work later, so they aren't written off.
        #expect(Throttle.unavailable(bot) == nil)
        #expect(Throttle.unavailable("ERROR: [youtube] abc: Video unavailable. This content isn't available, try again later. The current session has been rate-limited by YouTube for up to an hour.") == nil)
        #expect(Throttle.unavailable("ERROR: [youtube] abc: Unable to download webpage: <urlopen error timed out>") == nil)
        #expect(Throttle.unavailable("WARNING: [youtube] abc: This video is age-restricted; some formats may be missing") == nil)
    }

    @Test func skippedVideosAreSummed() {
        let s = Throttle.unavailable(in: [age, hidden, age.replacingOccurrences(of: "eb-C-LnwccI", with: "other"), bot])
        #expect(s.count == 3)
        #expect(Throttle.summary(s) == "2 age-restricted, 1 private")
    }

    @Test func repeatedStopsWaitLonger() {
        #expect((1...6).map { Throttle.pauseMinutes(first: 30, stopsInARow: $0) } == [30, 60, 120, 240, 240, 240])
        #expect((1...4).map { Throttle.pauseMinutes(first: 60, stopsInARow: $0) } == [60, 120, 240, 240])
        #expect(Throttle.pauseMinutes(first: 30, stopsInARow: 1_000) == 240)
    }

    @Test func aFailedDateLookupDoesNotHoldUpTheRest() {
        var rough = CatalogEntry(id: "a", key: "Youtube", title: "A", duration: "", url: "u")
        rough.date = "2026-12-01"; rough.dateApprox = true
        #expect(Engine.wantsDate(rough, failed: []))
        #expect(!Engine.wantsDate(rough, failed: ["a"]))
        let undated = CatalogEntry(id: "b", key: "Youtube", title: "B", duration: "", url: "u")
        #expect(Engine.wantsDate(undated, failed: ["a"]))
        var exact = undated; exact.date = "2026-12-01"
        #expect(!Engine.wantsDate(exact, failed: []))
        var ignored = undated; ignored.ignored = true
        #expect(!Engine.wantsDate(ignored, failed: []))
    }

    @Test func untitledVideosAreLookedUpAndLabelled() {
        var e = CatalogEntry(id: "abc", key: "Youtube", title: "abc", duration: "", url: "u")
        #expect(e.untitled && Engine.wantsLabel(e))
        e.date = ""   // looked up before, without finding out why
        #expect(Engine.wantsDate(e, failed: []))
        #expect(!Engine.wantsDate(e, failed: ["abc"]))
        e.unavailable = "private"
        #expect(!Engine.wantsLabel(e) && !Engine.wantsDate(e, failed: []))
        e.unavailable = nil; e.title = "Part 6"
        #expect(!e.untitled && !Engine.wantsDate(e, failed: []))
        e.title = "[Deleted video]"
        #expect(Engine.wantsLabel(e))

        let plain = "ERROR: [youtube] abc: Video unavailable"
        #expect(Throttle.unavailable(plain) == nil)
        #expect(Throttle.unavailable(plain, untitled: true)?.why == "unavailable")
        #expect(Throttle.unavailable(hidden, untitled: true)?.why == "private")
        #expect(Throttle.unavailable(bot, untitled: true) == nil)
        #expect(Throttle.unavailable("ERROR: [youtube] abc: Video unavailable. This content isn't available, try again later.", untitled: true) == nil)
        #expect(Throttle.unavailable("ERROR: [youtube] abc: Unable to download webpage: <urlopen error timed out>", untitled: true) == nil)
    }
}
