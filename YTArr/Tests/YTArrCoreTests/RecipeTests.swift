import Foundation
import XCTest
@testable import YTArrCore

/// Site recipes, tested against made-up pages (no network).
final class RecipeTests: XCTestCase {
    private func utcDate(_ y: Int, _ m: Int, _ d: Int) -> Date {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
        return c.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }

    func testPlaceholders() {
        let d = utcDate(2024, 2, 10)
        XCTAssertEqual(RecipeEngine.expand("{url}/archive?date={m}-{lastday}-{year}", sourceURL: "https://example.org/show/", page: 1, month: d),
                       "https://example.org/show/archive?date=2-29-2024")
        XCTAssertEqual(RecipeEngine.expand("https://example.org/{monthname}-{year}/{mon}/{month}", sourceURL: "", page: 1, month: d),
                       "https://example.org/february-2024/feb/02")
        XCTAssertEqual(RecipeEngine.expand("https://example.org/list/page/{page}/", sourceURL: "", page: 3, month: d),
                       "https://example.org/list/page/3/")
    }

    func testNewestAndOlderPages() {
        let now = utcDate(2024, 3, 5)
        let monthly = SiteRecipe(name: "M", listURL: "https://example.org/{monthname}-{year}", linkPattern: "x")
        XCTAssertEqual(RecipeEngine.newestPages(monthly, sourceURL: "", now: now),
                       ["https://example.org/march-2024", "https://example.org/february-2024"])
        XCTAssertEqual(RecipeEngine.olderPage(monthly, sourceURL: "", step: 3, now: now), "https://example.org/december-2023")
        XCTAssertFalse(RecipeEngine.olderUsesPages(monthly))

        var paged = SiteRecipe(name: "P", linkPattern: "x", olderURL: "{url}?page={page}")
        XCTAssertEqual(RecipeEngine.newestPages(paged, sourceURL: "https://example.org/show", now: now), ["https://example.org/show"])
        XCTAssertEqual(RecipeEngine.olderPage(paged, sourceURL: "https://example.org/show", step: 2, now: now), "https://example.org/show?page=3")
        XCTAssertTrue(RecipeEngine.olderUsesPages(paged))
        paged.firstPage = 0
        XCTAssertEqual(RecipeEngine.olderPage(paged, sourceURL: "https://example.org/show", step: 0, now: now), "https://example.org/show?page=0")

        let plain = SiteRecipe(name: "N", linkPattern: "x")
        XCTAssertNil(RecipeEngine.olderPage(plain, sourceURL: "https://example.org", step: 1))
    }

    func testListingWithNamedGroups() throws {
        let html = """
        <ul>
        <li><a class="ep" href="/2024/episode-12">Rock &amp; Roll &#8211; Part One</a> <span class="d">March 3, 2024</span></li>
        <li><a class="ep" href="/2024/episode-11">  Old
            Time   Music </a> <span class="d">February 25, 2024</span></li>
        <li><a class="ep" href="/2024/episode-12">Duplicate link</a> <span class="d">March 3, 2024</span></li>
        <li><a class="other" href="/about">About</a></li>
        </ul>
        """
        let items = try RecipeEngine.parseListing(html: html, pageURL: "https://example.org/shows/list",
            pattern: #"<a class="ep" href="(?<url>[^"]+)">(?<title>[^<]+)</a>\s*<span class="d">(?<date>[^<]+)</span>"#)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].url, "https://example.org/2024/episode-12")
        XCTAssertEqual(items[0].title, "Rock & Roll \u{2013} Part One")
        XCTAssertEqual(items[0].date, "2024-03-03")
        XCTAssertEqual(items[1].title, "Old Time Music")
        XCTAssertEqual(items[1].date, "2024-02-25")
    }

    func testListingFirstGroupJSONEscapedAndURLDate() throws {
        let html = #"<div data-player='{"title":"A","storyUrl":"https:\/\/news.example.com\/2024\/05\/06\/abc-123\/a-story"}'></div>"#
        let items = try RecipeEngine.parseListing(html: html, pageURL: "https://news.example.com/series/1",
                                                  pattern: #""storyUrl":"([^"]+)""#)
        XCTAssertEqual(items.map(\.url), ["https://news.example.com/2024/05/06/abc-123/a-story"])
        XCTAssertEqual(items[0].date, "2024-05-06")      // from the link itself
        XCTAssertNil(items[0].title)
        XCTAssertEqual(RecipeEngine.entryID(items[0].url), "a-story")
    }

    func testDateFormatOption() throws {
        let html = #"<a href="/e/7">Seven</a> (07.03.2024)"#
        let items = try RecipeEngine.parseListing(html: html, pageURL: "https://example.org/",
            pattern: #"<a href="(?<url>/e/\d+)">(?<title>[^<]+)</a> \((?<date>[^)]+)\)"#, dateFormat: "dd.MM.yyyy")
        XCTAssertEqual(items.first?.date, "2024-03-07")
    }

    func testEpisodePage() throws {
        let html = """
        <html><head>
        <meta property="og:title" content="Blues Hour &mdash; EXAMPLE RADIO" />
        <meta content="Two hours of blues." property="og:description">
        <meta property="og:image" content="/img/cover.jpg">
        <meta itemprop="datePublished" content="2024-08-05T00:00:49-0500"/>
        </head><body>
        <audio src="https://cdn.example.net/2024/0805_01.mp3"></audio>
        <a href="https://cdn.example.net/segments/0805_clip.mp3">clip</a>
        <a href="https://cdn.example.net/2024/0805_02.mp3?t=1&amp;x=2">hour 2</a>
        <a href="https://cdn.example.net/2024/0805_01.mp3">again</a>
        </body></html>
        """
        var r = SiteRecipe(name: "R", linkPattern: "x", mediaExclude: "segments", allMedia: true, titleCleanup: #"\s*—\s*EXAMPLE RADIO$"#)
        let ep = try RecipeEngine.parseEpisode(html: html, pageURL: "https://example.org/august-2024/2631", recipe: r)
        XCTAssertEqual(ep.title, "Blues Hour")
        XCTAssertEqual(ep.date, "2024-08-05")
        XCTAssertEqual(ep.description, "Two hours of blues.")
        XCTAssertEqual(ep.image, "https://example.org/img/cover.jpg")
        XCTAssertEqual(ep.media, ["https://cdn.example.net/2024/0805_01.mp3", "https://cdn.example.net/2024/0805_02.mp3?t=1&x=2"])

        r.allMedia = false
        XCTAssertEqual(try RecipeEngine.parseEpisode(html: html, pageURL: "https://example.org/x", recipe: r).media.count, 1)

        r.mediaPattern = #"href="([^"]+\.m4a)""#
        XCTAssertEqual(try RecipeEngine.parseEpisode(html: html, pageURL: "https://example.org/x", recipe: r).media, [])
    }

    func testEpisodePageWithoutDateMetaUsesTimeTag() throws {
        let html = #"<title>Sermon - Example Church</title><time class="x" datetime="2024-11-01">Nov 1</time><a href="/wp/audio.m4a">listen</a>"#
        let r = SiteRecipe(name: "R", linkPattern: "x", titleCleanup: #"\s*-\s*Example Church$"#)
        let ep = try RecipeEngine.parseEpisode(html: html, pageURL: "https://church.example.org/sermon/a-title/", recipe: r)
        XCTAssertEqual(ep.title, "Sermon")
        XCTAssertEqual(ep.date, "2024-11-01")
        XCTAssertEqual(ep.media, [])   // relative links aren't matched by the default pattern...
        var r2 = r; r2.mediaPattern = #"href="([^"]+\.m4a)""#
        XCTAssertEqual(try RecipeEngine.parseEpisode(html: html, pageURL: "https://church.example.org/sermon/a-title/", recipe: r2).media,
                       ["https://church.example.org/wp/audio.m4a"])   // ...but a custom one resolves them
        XCTAssertEqual(RecipeEngine.entryID("https://church.example.org/sermon/a-title/"), "a-title")
    }

    func testValidateAndHelpers() {
        XCTAssertNotNil(RecipeEngine.validate(SiteRecipe(name: "x", linkPattern: "")))
        XCTAssertNotNil(RecipeEngine.validate(SiteRecipe(name: "x", linkPattern: "(unclosed")))
        XCTAssertNotNil(RecipeEngine.validate(SiteRecipe(name: "x", linkPattern: "ok", mediaPattern: "[bad")))
        XCTAssertNil(RecipeEngine.validate(SiteRecipe(name: "x", linkPattern: #"href="(/e/\d+)""#)))
        XCTAssertEqual(RecipeEngine.unescape("a &amp; b &#39;c&#x27; &rsquo; &bogus; &"), "a & b 'c' \u{2019} &bogus; &")
        XCTAssertEqual(RecipeEngine.fileStem(title: "What/Why: A \"Show\"?", date: "2024-01-02", part: 2, parts: 2),
                       "2024-01-02 - What-Why- A -Show-- - Part 2")
        XCTAssertEqual(RecipeEngine.fileStem(title: "", date: nil, part: 1, parts: 1), "Episode")
        XCTAssertEqual(RecipeEngine.parseDate("Aug 5, 2024", format: ""), "2024-08-05")
        XCTAssertNil(RecipeEngine.parseDate("soon", format: ""))
    }

    func testOldStateWithoutRecipesStillLoads() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ytarr-state-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        var old = Store.State()
        old.sources = [Source(name: "S", url: "https://www.youtube.com/@x", profileID: Profile.builtins[0].id)]
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        var obj = try JSONSerialization.jsonObject(with: enc.encode(old)) as! [String: Any]
        obj.removeValue(forKey: "recipes")
        try JSONSerialization.data(withJSONObject: obj).write(to: url)
        let store = Store(url: url)
        let st = await store.snapshot()
        XCTAssertEqual(st.sources.count, 1)
        XCTAssertNil(st.recipes)
        XCTAssertFalse(st.sources[0].usesRecipe)
    }
}
