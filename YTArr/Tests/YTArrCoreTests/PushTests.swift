import XCTest
import Foundation
@testable import YTArrCore

final class PushTests: XCTestCase {
    private let note = Engine.Notice(kind: .problem, title: "YTArr: Café & Co", body: "Error: low disk space")

    func testNtfyRequest() throws {
        var s = Settings()
        XCTAssertFalse(Push.configured(s))
        s.pushService = "ntfy"
        XCTAssertFalse(Push.configured(s))                       // needs a topic
        s.ntfyTopic = "my-secret-topic"; s.ntfyToken = "tk_123"
        XCTAssertTrue(Push.configured(s))
        let r = try XCTUnwrap(Push.request(for: note, settings: s))
        XCTAssertEqual(r.url?.absoluteString, "https://ntfy.sh")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer tk_123")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(r.httpBody)) as? [String: Any])
        XCTAssertEqual(json["topic"] as? String, "my-secret-topic")
        XCTAssertEqual(json["title"] as? String, "YTArr: Café & Co")
        XCTAssertEqual(json["priority"] as? Int, 4)
        s.ntfyServer = "http://nas.local:8080/"
        XCTAssertEqual(Push.request(for: note, settings: s)?.url?.absoluteString, "http://nas.local:8080")
    }

    func testPushoverRequestAndKinds() throws {
        var s = Settings()
        s.pushService = "pushover"; s.pushoverUserKey = "u123"; s.pushoverAppToken = "a456"
        XCTAssertTrue(Push.configured(s))
        let r = try XCTUnwrap(Push.request(for: note, settings: s))
        let body = String(data: try XCTUnwrap(r.httpBody), encoding: .utf8)!
        XCTAssertTrue(body.contains("token=a456") && body.contains("user=u123") && body.contains("priority=1"))
        XCTAssertTrue(body.contains("title=YTArr%3A%20Caf%C3%A9%20%26%20Co"))
        s.pushOnProblem = false
        XCTAssertFalse(Push.wants(.problem, s))
        XCTAssertTrue(Push.wants(.downloaded, s))
    }
}
