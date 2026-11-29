import XCTest
import Foundation
@testable import YTArrCore

final class CleanupTests: XCTestCase {
    private func rec(_ id: String, _ daysAgo: Double) -> DownloadRecord {
        DownloadRecord(date: Date().addingTimeInterval(-daysAgo * 86400), sourceName: "S", videoID: id, title: id, path: "/x/\(id).mp4")
    }

    func testKeepsNewestAndSkipsMissingFiles() {
        let eps = [rec("a", 5), rec("b", 1), rec("c", 3), rec("d", 2)]
        let plan = Cleanup.plan(eps, keep: 2) { $0 != "/x/d.mp4" }   // d's file is already gone
        XCTAssertEqual(plan.remove.map(\.videoID), ["a"])
        XCTAssertEqual(plan.gone.map(\.videoID), ["d"])
    }

    func testFindsSidecarsButNotOtherVideos() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ytarr-cleanup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for n in ["Show.mp4", "Show.nfo", "Show.info.json", "Show.en.srt", "Show 2.mp4", "Other.mp4"] {
            FileManager.default.createFile(atPath: dir.appendingPathComponent(n).path, contents: Data())
        }
        let names = Cleanup.files(forVideoAt: dir.appendingPathComponent("Show.mp4").path).map(\.lastPathComponent)
        XCTAssertEqual(Set(names), ["Show.mp4", "Show.nfo", "Show.info.json", "Show.en.srt"])
    }
}
