import XCTest
@testable import YTArrCore

final class DiskGuardTests: XCTestCase {
    func testLowDiskGuard() {
        XCTAssertNil(Engine.lowDisk("/tmp", minGB: 0))                       // turned off
        XCTAssertNotNil(Engine.lowDisk("/tmp", minGB: 100_000_000))          // more than any disk has
        XCTAssertNotNil(Engine.freeSpaceGB(at: "/tmp/does/not/exist/yet"))   // falls back to the nearest existing folder
        XCTAssertTrue(Engine.lowDisk("/tmp", minGB: 100_000_000)!.contains("low disk space"))
    }
}
