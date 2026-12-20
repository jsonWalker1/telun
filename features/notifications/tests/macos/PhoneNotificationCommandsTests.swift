import XCTest
@testable import BridgeyMac

final class PhoneNotificationCommandsTests: XCTestCase {
    private let token = String(repeating: "b", count: 64)

    private func json(_ data: Data?) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(data)) as? [String: Any])
    }

    func testDismissCarriesTheId() throws {
        XCTAssertEqual(try json(PhoneNotificationCommands.dismiss("n1"))["notificationId"] as? String, "n1")
    }

    func testDismissRefusesEmptyAndOverlongIds() {
        XCTAssertNil(PhoneNotificationCommands.dismiss(""))
        XCTAssertNil(PhoneNotificationCommands.dismiss(String(repeating: "x", count: 513)))
        XCTAssertNotNil(PhoneNotificationCommands.dismiss(String(repeating: "x", count: 512)))
    }

    func testAnActionCarriesTokenAndReply() throws {
        let body = try json(PhoneNotificationCommands.action(notificationID: "n", actionToken: token, replyText: "ok", route: nil))
        XCTAssertEqual(body["actionToken"] as? String, token)
        XCTAssertEqual(body["replyText"] as? String, "ok")
    }

    func testAnActionNeedsAWellFormedToken() {
        XCTAssertNil(PhoneNotificationCommands.action(notificationID: "n", actionToken: "short", replyText: nil, route: nil))
        XCTAssertNil(PhoneNotificationCommands.action(notificationID: "n", actionToken: String(repeating: "G", count: 64), replyText: nil, route: nil))
    }

    func testAReplyIsBounded() {
        let long = String(repeating: "r", count: PhoneNotificationCommands.maxReplyLength + 1)
        XCTAssertNil(PhoneNotificationCommands.action(notificationID: "n", actionToken: token, replyText: long, route: nil))
    }

    func testAnUnknownAudioRouteIsRefused() {
        XCTAssertNil(PhoneNotificationCommands.action(notificationID: "n", actionToken: token, replyText: nil, route: "not-a-route"))
    }
}
