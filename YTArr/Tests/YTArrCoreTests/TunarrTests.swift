import Foundation
import Testing
@testable import YTArrCore

/// Stands in for Tunarr's API: keeps remote streams and playlists in memory and counts what was sent.
private actor FakeTunarr {
    var programs: [[String: Any]] = []
    var shows: [String: (name: String, ids: [String])] = [:]
    var calls: [String] = []
    var refuse: (code: Int, message: String)?

    func addByHand(_ title: String, videoID: String) {
        programs.append(["id": "hand", "title": title, "streamUrl": "https://www.youtube.com/watch?v=\(videoID)", "provider": "yt-dlp", "durationMs": 180_000])
    }
    func addShow(_ id: String, _ name: String) { shows[id] = (name, []) }
    func deleteShow(_ id: String) { shows[id] = nil }
    func setRefuse(_ r: (code: Int, message: String)?) { refuse = r }
    func clearCalls() { calls = [] }
    func showName(_ id: String) -> String? { shows[id]?.name }
    func showCount() -> Int { shows.count }
    func programTitles() -> [String] { programs.map { $0["title"] as? String ?? "?" } }
    func titles(_ id: String) -> [String] {
        (shows[id]?.ids ?? []).map { i in programs.first { $0["id"] as? String == i }?["title"] as? String ?? "?" }
    }

    func handle(_ method: String, _ path: String, _ body: Data?) throws -> (Int, Data) {
        calls.append(method + " " + path)
        let b = try body.map { try JSONSerialization.jsonObject(with: $0) as! [String: Any] } ?? [:]
        func reply(_ code: Int, _ o: Any) throws -> (Int, Data) { (code, try JSONSerialization.data(withJSONObject: o)) }
        func show(_ id: String) -> [String: Any] { ["id": id, "name": shows[id]!.name, "contentCount": shows[id]!.ids.count] }
        let ids = (b["programs"] as? [[String: Any]])?.compactMap { $0["id"] as? String }
        let last = String(path.split(separator: "/").last ?? "")
        if method == "GET", path.hasPrefix("/remote-programs?") {
            let q = URLComponents(string: path)!.queryItems!, page = Int(q[0].value!)!, limit = Int(q[1].value!)!
            let slice = Array(programs.dropFirst((page - 1) * limit).prefix(limit))
            return try reply(200, ["total": programs.count, "size": slice.count, "offset": (page - 1) * limit, "result": slice])
        }
        if method == "POST", path == "/remote-programs" {
            if let r = refuse { return try reply(r.code, ["message": r.message]) }
            var p = b; p["id"] = "p\(programs.count)"; programs.append(p)
            return try reply(201, p)
        }
        if method == "PUT", path.hasPrefix("/remote-programs/"), let i = programs.firstIndex(where: { $0["id"] as? String == last }) {
            for (k, v) in b { programs[i][k] = v }
            return try reply(200, programs[i])
        }
        if path == "/custom-shows" {
            if method == "GET" { return try reply(200, shows.keys.sorted().map(show)) }
            let id = "s\(shows.count + 1)"; shows[id] = (b["name"] as! String, ids ?? [])
            return try reply(201, show(id))
        }
        guard shows[last] != nil else { return (404, Data()) }
        if method == "PUT" { shows[last] = (b["name"] as? String ?? shows[last]!.name, ids ?? shows[last]!.ids) }
        return try reply(200, show(last))
    }

    nonisolated var transport: Tunarr.Transport { { try await self.handle($0, $1, $2) } }
}

private func entry(_ id: String, _ date: String? = nil, length: String = "10:00", section: String? = nil, title: String? = nil) -> CatalogEntry {
    var e = CatalogEntry(id: id, key: "Youtube", title: title ?? "Video \(id)", duration: length, url: "https://www.youtube.com/watch?v=\(id)")
    e.date = date; e.section = section
    return e
}

private func source(_ order: TunarrOrder = .oldest, kind: SourceKind = .channel) -> Source {
    var s = Source(name: "S", url: "https://www.youtube.com/@s", kind: kind, profileID: UUID())
    s.tunarrPlaylist = "My playlist"; s.tunarrOrder = order; s.skipShorts = false; s.skipLive = false
    return s
}

struct TunarrTests {
    // MARK: Picking and ordering

    @Test func readsLengths() {
        #expect(Tunarr.milliseconds("45") == 45_000)
        #expect(Tunarr.milliseconds("7:20") == 440_000)
        #expect(Tunarr.milliseconds("11:40:10") == 42_010_000)
        for bad in ["", "NA", "0", "0:00", "1:", "a:b", "-5"] { #expect(Tunarr.milliseconds(bad) == nil) }
    }

    /// Channel tabs are newest first. Rough dates (all the same day here) must not reorder them.
    @Test func channelKeepsYouTubesOrderAndInterleavesTabs() throws {
        let list = [entry("v3", "2025-12-31"), entry("v2", "2024-12-31"), entry("v1", "2024-12-31"), entry("l1", "2025-06-01", section: "live")]
        #expect(try Tunarr.plan(source(.newest), list).items.map(\.videoID) == ["v3", "l1", "v2", "v1"])
        #expect(try Tunarr.plan(source(.oldest), list).items.map(\.videoID) == ["v1", "v2", "l1", "v3"])
    }

    /// A playlist's own order can be anything; same-day parts stay in the playlist's order.
    @Test func playlistSortsByDate() throws {
        let list = [entry("b1", "2025-02-01"), entry("b2", "2025-02-01"), entry("b3"), entry("a", "2024-01-01")]
        #expect(try Tunarr.plan(source(.oldest, kind: .playlist), list).items.map(\.videoID) == ["a", "b1", "b2", "b3"])
        #expect(try Tunarr.plan(source(.newest, kind: .playlist), list).items.map(\.videoID) == ["b3", "b2", "b1", "a"])
        #expect(try Tunarr.plan(source(.listed, kind: .playlist), list).items.map(\.videoID) == ["b1", "b2", "b3", "a"])
    }

    @Test func shuffleStaysPutWhenVideosAreAdded() throws {
        let s = source(.shuffled), list = (0..<40).map { entry("v\($0)") }
        let first = try Tunarr.plan(s, list).items.map(\.videoID)
        #expect(first != list.map(\.id) && Set(first) == Set(list.map(\.id)))
        #expect(try Tunarr.plan(s, [entry("new")] + list).items.map(\.videoID).filter { $0 != "new" } == first)
    }

    @Test func leavesOutWhatTunarrCannotPlay() throws {
        var hidden = entry("hidden"), aged = entry("aged")
        hidden.ignored = true; aged.unavailable = "age-restricted"
        let list = [entry("ok"), hidden, aged, entry("gone", title: "[Private video]"), entry("nolength", length: ""),
                    entry("s", section: "short"), entry("ok")]
        var s = source(); s.skipShorts = true
        let plan = try Tunarr.plan(s, list)
        #expect(plan.items.map(\.videoID) == ["ok"])
        #expect(plan.unavailable == 2 && plan.noLength == 1)
    }

    @Test func titleFilter() throws {
        var s = source(); s.tunarrTitle = "horror|cozy"
        let list = [entry("a", title: "HORROR night"), entry("b", title: "Racing"), entry("c", title: "A cozy game")]
        #expect(Set(try Tunarr.plan(s, list).items.map(\.videoID)) == ["a", "c"])
        s.tunarrTitle = "("
        #expect(throws: Tunarr.Failure.badTitleFilter) { try Tunarr.plan(s, list) }
    }

    // MARK: Sending

    private func items(_ n: Int, from: Int = 0) throws -> [Tunarr.Item] {
        try Tunarr.plan(source(.listed, kind: .playlist), (from..<from + n).map { entry("v\($0)") }).items
    }

    @Test func firstSendThenOnlyWhatChanged() async throws {
        let t = FakeTunarr()
        let a = try await Tunarr.sync(try items(450), name: "P", showID: nil, fingerprint: nil, force: false, send: t.transport)
        #expect(a.count == 450 && a.added == 450 && a.changed)
        #expect(await t.titles(a.showID).first == "Video v0")

        // Nothing new: no writes at all.
        await t.clearCalls()
        let b = try await Tunarr.sync(try items(450), name: "P", showID: a.showID, fingerprint: a.fingerprint, force: false, send: t.transport)
        #expect(!b.changed)
        #expect(await t.calls == ["GET /custom-shows/\(a.showID)"])

        // One new video: one new stream (the other 450 are found across pages), one playlist update, order kept.
        await t.clearCalls()
        let c = try await Tunarr.sync(try items(451), name: "P", showID: a.showID, fingerprint: a.fingerprint, force: false, send: t.transport)
        #expect(c.added == 1 && c.showID == a.showID)
        #expect(await t.calls.filter { !$0.hasPrefix("GET") } == ["POST /remote-programs", "PUT /custom-shows/\(a.showID)"])
        #expect(await t.titles(a.showID).last == "Video v450")
    }

    @Test func leavesOthersThingsAlone() async throws {
        let t = FakeTunarr()
        await t.addShow("mine", "P")
        await #expect(throws: Tunarr.Failure.nameTaken("P")) {
            try await Tunarr.sync(try self.items(2), name: "P", showID: nil, fingerprint: nil, force: true, send: t.transport)
        }
        #expect(await t.calls.allSatisfy { $0.hasPrefix("GET") })

        // A stream somebody added by hand for the same video isn't reused or edited.
        await t.addByHand("TEST", videoID: "v0")
        let r = try await Tunarr.sync(try items(2), name: "Q", showID: nil, fingerprint: nil, force: false, send: t.transport)
        #expect(r.added == 2)
        #expect(await t.programTitles().first == "TEST")
    }

    @Test func shrinkingALotNeedsTheButton() async throws {
        let t = FakeTunarr()
        let a = try await Tunarr.sync(try items(40), name: "P", showID: nil, fingerprint: nil, force: false, send: t.transport)
        await #expect(throws: Tunarr.Failure.tooManyGone(have: 40, now: 10)) {
            try await Tunarr.sync(try self.items(10), name: "P", showID: a.showID, fingerprint: a.fingerprint, force: false, send: t.transport)
        }
        await #expect(throws: Tunarr.Failure.empty) {
            try await Tunarr.sync([], name: "P", showID: a.showID, fingerprint: a.fingerprint, force: true, send: t.transport)
        }
        #expect(await t.titles(a.showID).count == 40)
        let r = try await Tunarr.sync(try items(10), name: "P", showID: a.showID, fingerprint: a.fingerprint, force: true, send: t.transport)
        #expect(r.count == 10)
        #expect(await t.titles(a.showID).count == 10)
        #expect(await t.programTitles().count == 40)     // nothing is deleted
    }

    @Test func deletedPlaylistIsMadeAgainAndRenamesFollow() async throws {
        let t = FakeTunarr()
        let a = try await Tunarr.sync(try items(3), name: "P", showID: nil, fingerprint: nil, force: false, send: t.transport)
        let b = try await Tunarr.sync(try items(3), name: "New name", showID: a.showID, fingerprint: a.fingerprint, force: false, send: t.transport)
        #expect(b.showID == a.showID && b.changed)
        #expect(await t.showName(a.showID) == "New name")
        await t.deleteShow(a.showID); await t.addShow("other", "Other")
        let c = try await Tunarr.sync(try items(3), name: "P", showID: a.showID, fingerprint: b.fingerprint, force: false, send: t.transport)
        #expect(c.added == 0 && c.changed)
        #expect(await t.titles(c.showID).count == 3)
    }

    @Test func passesOnTunarrsOwnMessageAndCarriesOnLater() async throws {
        let t = FakeTunarr()
        await t.setRefuse((400, "yt-dlp is not available on this server"))
        await #expect(throws: Tunarr.Failure.http(400, "yt-dlp is not available on this server")) {
            try await Tunarr.sync(try self.items(3), name: "P", showID: nil, fingerprint: nil, force: false, send: t.transport)
        }
        #expect(await t.showCount() == 0)
        await t.setRefuse(nil)
        #expect(try await Tunarr.sync(try items(3), name: "P", showID: nil, fingerprint: nil, force: false, send: t.transport).added == 3)
    }

    // MARK: Around it

    @Test func olderStateFilesStillLoad() throws {
        let e = try JSONDecoder().decode(CatalogEntry.self, from: Data(#"{"id":"a","key":"Youtube","title":"T","duration":"1:00","url":"u","downloaded":false}"#.utf8))
        #expect(e.unavailable == nil)
        var s = source(); s.tunarrPlaylist = nil
        #expect(!s.sendsToTunarr)
        s.tunarrPlaylist = "P"; #expect(s.sendsToTunarr)
        s.url = "https://archive.org/search?query=x"; #expect(!s.sendsToTunarr)
    }

    @Test func fullListOnceAWeek() {
        let now = Date(); var s = source()
        #expect(Engine.wantsFullList(s, now: now))
        s.fullListAt = now.addingTimeInterval(-3 * 86_400); #expect(!Engine.wantsFullList(s, now: now))
        s.fullListAt = now.addingTimeInterval(-8 * 86_400); #expect(Engine.wantsFullList(s, now: now))
        s.tunarrPlaylist = nil; #expect(!Engine.wantsFullList(s, now: now))
    }
}
