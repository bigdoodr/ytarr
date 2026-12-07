import Foundation
import XCTest
@testable import YTArrCore

final class SonarrArchiveTests: XCTestCase {
    // A made-up show: two seasons, aired weekly.
    let eps = [
        SonarrEpisode(season: 1, episode: 1, title: "Pilot", airDate: "1971-01-02"),
        SonarrEpisode(season: 1, episode: 2, title: "Jane Doe, Bob Smith", airDate: "1971-01-09"),
        SonarrEpisode(season: 1, episode: 3, title: "Mary Major & The Roadrunners", airDate: "1971-01-16"),
        SonarrEpisode(season: 2, episode: 1, title: "Carl Example, Dana Sample, Lee Person", airDate: "1972-09-16"),
        SonarrEpisode(season: 0, episode: 1, title: "Special", airDate: "1970-12-01"),   // never in the API result, but harmless
    ].filter { $0.season > 0 }

    func testMatchStrategies() {
        let l = EpisodeMatcher.lookups(eps)
        func m(_ n: String) -> EpisodeMatcher.Match? { EpisodeMatcher.match(n, showName: "Country Hour", l).match }

        XCTAssertEqual(m("Country Hour 1971 No 3.mp4")?.episode.episode, 3)                       // broadcast number
        XCTAssertEqual(m("country_hour_s02e01.mkv")?.episode.season, 2)                            // S##E##
        XCTAssertEqual(m("20240101 - Country Hour January 9th, 1971 [abc].mp4")?.episode.episode, 2) // written date
        XCTAssertEqual(m("country-hour-1-16-1971.mp4")?.episode.episode, 3)                        // M-D-YYYY
        XCTAssertEqual(m("Country Hour 1972-09-16.mp4")?.episode.season, 2)                        // ISO date
        let g = m("Country Hour 1972 with Dana Sample.mp4")
        XCTAssertEqual(g?.episode.season, 2); XCTAssertEqual(g?.confidence, .medium)              // 2 guest words
        XCTAssertEqual(m("Country Hour 1971 Roadrunners.mp4")?.confidence, .low)                  // 1 word
        XCTAssertNil(m("Country Hour bloopers.mp4"))
        XCTAssertEqual(EpisodeMatcher.match("Country Hour 1999 something.mp4", showName: "Country Hour", l).reason,
                       "nothing in 1999 shares words with the name")
        XCTAssertNil(m("Country Hour 2-30-1971.mp4"))                                              // not a real date
    }

    func testFileNameAndPlanAndApply() throws {
        XCTAssertEqual(EpisodeMatcher.fileName(show: "Country: Hour", eps[1], ext: "mp4"),
                       "Country- Hour - S01E02 - Jane Doe, Bob Smith.mp4")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ytarr-sonarr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("19710102 - Country Hour No 1 [x1].mp4")
        let b = dir.appendingPathComponent("Country Hour mystery.mp4")
        let audio = dir.appendingPathComponent("Country Hour No 2.mp3")
        for f in [a, b, audio] { try Data([1]).write(to: f) }
        try Data([2]).write(to: dir.appendingPathComponent("19710102 - Country Hour No 1 [x1].nfo"))

        let plan = SonarrRenamer.plan(paths: [a.path, b.path, audio.path, a.path], showName: "Country Hour", episodes: eps)
        XCTAssertEqual(plan.count, 2)                                  // audio skipped, duplicate path skipped
        let hit = try XCTUnwrap(plan.first { $0.path == a.path })
        XCTAssertEqual((hit.newPath! as NSString).lastPathComponent, "Country Hour - S01E01 - Pilot.mp4")
        XCTAssertNil(plan.first { $0.path == b.path }?.match)

        let moved = SonarrRenamer.apply(plan)
        XCTAssertEqual(moved.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Country Hour - S01E01 - Pilot.mp4").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Country Hour - S01E01 - Pilot.nfo").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: b.path))
    }

    func testArchiveSearchLinks() {
        XCTAssertEqual(ArchiveSearch.query(from: "https://archive.org/search?query=country+hour"), "country hour")
        XCTAssertEqual(ArchiveSearch.query(from: "https://archive.org/search?query=country%20hour&and%5B%5D=mediatype%3A%22movies%22"),
                       "(country hour) AND mediatype:\"movies\"")
        XCTAssertEqual(ArchiveSearch.query(from: "https://archive.org/advancedsearch.php?q=collection%3Afoo&rows=50"), "collection:foo")
        XCTAssertNil(ArchiveSearch.query(from: "https://archive.org/details/some-item"))
        XCTAssertNil(ArchiveSearch.query(from: "https://example.com/search?query=x"))
        XCTAssertNil(ArchiveSearch.query(from: "https://archive.org/search?query="))
    }

    func testOnlyYouTubeSourcesWaitOutAYouTubePause() {
        func src(_ u: String) -> Source { Source(name: "s", url: u, profileID: UUID()) }
        XCTAssertTrue(src("https://www.youtube.com/@someone").isYouTube)
        XCTAssertTrue(src("https://youtu.be/abc").isYouTube)
        XCTAssertFalse(src("https://archive.org/search?query=country+hour").isYouTube)
        XCTAssertFalse(src("https://vimeo.com/channels/x").isYouTube)
        var r = src("https://www.youtube.com/@someone"); r.recipeID = UUID()
        XCTAssertFalse(r.isYouTube)
    }

    func testPickedDownloadsAreHeldThroughAPause() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hold-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = Store(url: url)
        let s = Source(name: "S", url: "https://www.youtube.com/@x", profileID: Profile.builtins[0].id)
        await store.upsert(s)
        await store.holdDownloads(s.id, ["a", "b"])
        await store.holdDownloads(s.id, ["b", "c"])
        await store.holdDownloads(UUID(), ["gone"])   // source no longer exists
        let again = Store(url: url)                    // survives a restart
        let n = await again.pendingDownloadCount()
        XCTAssertEqual(n, 4)
        let held = await again.takePendingDownloads()
        XCTAssertEqual(held.count, 1)
        XCTAssertEqual(held.first?.0, s.id)
        XCTAssertEqual(held.first?.1, ["a", "b", "c"])
        let after = await again.takePendingDownloads()
        XCTAssertTrue(after.isEmpty)
    }

    func testURLsTypedWithoutHTTPSGetIt() {
        XCTAssertEqual(Source.normalizedURL(" archive.org/search?query=x "), "https://archive.org/search?query=x")
        XCTAssertEqual(Source.normalizedURL("youtube.com/@name"), "https://youtube.com/@name")
        XCTAssertEqual(Source.normalizedURL("//example.com/a"), "https://example.com/a")
        XCTAssertEqual(Source.normalizedURL("http://mac-mini.local/feed"), "http://mac-mini.local/feed")
        XCTAssertEqual(Source.normalizedURL("https://a.b/c"), "https://a.b/c")
        XCTAssertEqual(Source.normalizedURL("{url}?page={page}"), "{url}?page={page}")
        XCTAssertEqual(Source.normalizedURL(""), "")
    }

    func testArchiveSearchParse() throws {
        let json = #"""
        {"responseHeader":{},"response":{"numFound":2,"start":0,"docs":[
          {"identifier":"country-hour-1971-01-02","title":"Country Hour 1971-01-02","date":"1971-01-02T00:00:00Z","publicdate":"2015-03-01T10:00:00Z"},
          {"identifier":"country-hour-misc","title":["Misc clips"],"publicdate":"2016-05-06T00:00:00Z"},
          {"title":"no identifier"}]}}
        """#
        let r = try XCTUnwrap(ArchiveSearch.parse(Data(json.utf8)))
        XCTAssertEqual(r.total, 2)
        XCTAssertEqual(r.entries.map(\.id), ["country-hour-1971-01-02", "country-hour-misc"])
        XCTAssertEqual(r.entries[0].date, "1971-01-02")
        XCTAssertEqual(r.entries[1].date, "2016-05-06")
        XCTAssertEqual(r.entries[1].title, "Misc clips")
        XCTAssertEqual(r.entries[0].url, "https://archive.org/details/country-hour-1971-01-02")
        XCTAssertEqual(r.entries[0].key.lowercased(), "archiveorg")
        let u = try XCTUnwrap(ArchiveSearch.apiURL(query: "a b", page: 2, rows: 200)).absoluteString
        XCTAssertTrue(u.contains("q=a%20b") && u.contains("page=2") && u.contains("output=json"))
    }
}
