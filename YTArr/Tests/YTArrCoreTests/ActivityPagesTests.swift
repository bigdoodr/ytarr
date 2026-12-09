import XCTest
@testable import YTArrCore

final class ActivityPagesTests: XCTestCase {
    private func state(_ n: Int) -> Store.State {
        var st = Store.State()
        st.history = (0..<n).map { DownloadRecord(date: Date(), sourceName: "S", videoID: "v\($0)", title: "Video \($0)", path: "/p/\($0)") }
        return st
    }

    func testHistoryIsPaginated() {
        let html = Pages.history(state(60), page: 2)
        XCTAssertTrue(html.contains("Page 2 of 3, 60 downloads"))
        XCTAssertTrue(html.contains("Video 25<"))
        XCTAssertTrue(html.contains("Video 49<"))
        XCTAssertFalse(html.contains("Video 24<"))
        XCTAssertFalse(html.contains("Video 50<"))
        XCTAssertTrue(html.contains("/activity/history?page=3"))
    }

    func testHistoryClampsPageAndHandlesEmpty() {
        XCTAssertTrue(Pages.history(state(10), page: 9).contains("Video 9<"))
        XCTAssertFalse(Pages.history(state(10), page: 1).contains("Page 1 of"))   // one page: no pager
        XCTAssertTrue(Pages.history(state(0), page: 1).contains("Nothing downloaded yet."))
    }

    func testActivityListsRunningAndQueued() {
        var s = Engine.Status(running: "Channel A", progress: "42%", queued: [], updating: false)
        s.currentIsDownload = true
        s.waiting = [Engine.QueuedItem(source: "Channel B", what: "Download 3 picked videos"),
                     Engine.QueuedItem(source: "Channel C", what: "Check for new videos")]
        let html = Pages.activity(s)
        XCTAssertTrue(html.contains("Channel A") && html.contains("42%") && html.contains("Downloading"))
        XCTAssertTrue(html.contains("Queued (2)") && html.contains("Channel B") && html.contains("Channel C"))
        XCTAssertTrue(html.contains("href=\"/activity/history\""))
        XCTAssertTrue(html.contains("href=\"/activity/log\""))
    }

    func testDownloadsBarOnEveryPage() {
        var s = Engine.Status(running: nil, progress: "", queued: [], updating: false)
        XCTAssertTrue(H.page("Sources", active: "sources", status: s, "").contains("action=\"/downloads/pause\""))
        s.downloadsPaused = true; s.downloadsNote = "Downloads paused"
        let paused = H.page("Profiles", active: "profiles", status: s, "")
        XCTAssertTrue(paused.contains("action=\"/downloads/resume\""))
        XCTAssertTrue(paused.contains("Paused"))
    }

    func testBackPathStaysOnSite() {
        XCTAssertEqual(backPath("http://mac-mini.local:8686/sources/x?tab=shorts", fallback: "/activity"), "/sources/x?tab=shorts")
        XCTAssertEqual(backPath("http://localhost:8686/", fallback: "/activity"), "/")
        XCTAssertEqual(backPath(nil, fallback: "/activity"), "/activity")
        XCTAssertEqual(backPath("http://localhost:8686/login", fallback: "/activity"), "/activity")
        XCTAssertEqual(backPath("not a url with spaces", fallback: "/activity"), "/activity")
    }
}
