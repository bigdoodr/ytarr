import Foundation
import XCTest
@testable import YTArrCore

final class PodcastTests: XCTestCase {
    func testFeedItemsAndXML() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ytarr-test-\(UUID().uuidString).m4a")
        try Data(repeating: 1, count: 1234).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let recs = [DownloadRecord(date: Date(timeIntervalSince1970: 1_700_000_000), sourceName: "S", videoID: "abc", title: "Tom & \"Jerry\" <1>", path: file.path),
                    DownloadRecord(date: Date(), sourceName: "S", videoID: "gone", title: "Deleted file", path: "/nonexistent/file.m4a")]
        var c = CatalogEntry(id: "abc", key: "Youtube", title: "x", duration: "12:34", url: "u")
        c.date = "2024-05-06"
        let items = PodcastFeed.items(records: recs, catalog: [c])
        XCTAssertEqual(items.count, 1)                       // the missing file is left out
        XCTAssertEqual(items[0].bytes, 1234)
        let xml = PodcastFeed.xml(title: "My <Show>", feedLink: "http://h/feed.xml", mediaBase: "http://h/media/", items: items)
        XCTAssertTrue(xml.contains("My &lt;Show&gt;"))
        XCTAssertTrue(xml.contains("Tom &amp; &quot;Jerry&quot; &lt;1&gt;"))
        XCTAssertTrue(xml.contains("enclosure url=\"http://h/media/abc.m4a\" length=\"1234\" type=\"audio/mp4\""))
        XCTAssertTrue(xml.contains("<itunes:duration>12:34</itunes:duration>"))
        XCTAssertTrue(xml.contains("Mon, 06 May 2024 12:00:00 +0000"))   // upload date, not download date
        XCTAssertTrue(XMLParser(data: Data(xml.utf8)).parse())   // well-formed
    }
}
