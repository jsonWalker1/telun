import Foundation
import XCTest
@testable import BridgeyMac

final class NotificationStackTests: XCTestCase {
    private func item(_ id: String, device: String = "phone", package: String = "com.whatsapp",
                      conversation: String? = nil, at seconds: TimeInterval = 0) -> PhoneNotification {
        PhoneNotification(id: "\(device):\(id)", deviceID: device, notificationID: id, packageName: package,
                          applicationName: "WhatsApp", title: "Jana", text: "text \(id)", conversationID: conversation,
                          postedAt: Date(timeIntervalSince1970: seconds), openToken: nil, replyToken: nil)
    }

    func testPostReplacesTheEarlierCopyAndMovesItToTheTop() {
        var stack = NotificationStack()
        stack.upsert(item("a"))
        stack.upsert(item("b", at: 1))
        stack.upsert(item("a", at: 5))
        XCTAssertEqual(stack.items.map(\.notificationID), ["a", "b"])
        XCTAssertEqual(stack.items.first?.postedAt, Date(timeIntervalSince1970: 5))
    }

    func testAResyncKeepsThePhonesOrder() {
        var stack = NotificationStack()
        stack.upsert(item("new", at: 20))
        stack.upsert(item("old", at: 10)) // re-posted after the newer one on reconnect
        XCTAssertEqual(stack.items.map(\.notificationID), ["new", "old"])
    }

    func testGroupsByConversationElseByAppNewestGroupFirst() {
        var stack = NotificationStack()
        stack.upsert(item("1", conversation: "jana", at: 1))
        stack.upsert(item("2", conversation: "petr", at: 2))
        stack.upsert(item("3", conversation: "jana", at: 3))
        stack.upsert(item("4", package: "com.google.android.gm", at: 4))
        stack.upsert(item("5", package: "com.google.android.gm", conversation: "", at: 5))
        let groups = stack.groups
        XCTAssertEqual(groups.map { $0.items.map(\.notificationID) }, [["5", "4"], ["3", "1"], ["2"]])
        XCTAssertEqual(groups[1].newest.notificationID, "3")
    }

    func testTheSameConversationOnTwoPhonesIsTwoGroups() {
        var stack = NotificationStack()
        stack.upsert(item("1", device: "a", conversation: "jana"))
        stack.upsert(item("1", device: "b", conversation: "jana"))
        XCTAssertEqual(stack.groups.count, 2)
    }

    func testSyncRemoveAndForgetTouchOnlyTheirDevice() {
        var stack = NotificationStack()
        stack.upsert(item("1", device: "a"))
        stack.upsert(item("2", device: "a"))
        stack.upsert(item("1", device: "b"))
        stack.sync(deviceID: "a", keeping: ["2"])
        XCTAssertEqual(Set(stack.items.map(\.id)), ["a:2", "b:1"])
        stack.remove(id: "a:2")
        XCTAssertEqual(stack.items.map(\.id), ["b:1"])
        stack.removeDevice("b")
        XCTAssertTrue(stack.items.isEmpty)
    }

    func testStackIsBounded() {
        var stack = NotificationStack()
        (0..<(NotificationStack.maximumItems + 5)).forEach { stack.upsert(item("\($0)", at: TimeInterval($0))) }
        XCTAssertEqual(stack.items.count, NotificationStack.maximumItems)
        XCTAssertEqual(stack.items.first?.notificationID, "\(NotificationStack.maximumItems + 4)")
    }

    func testMissedMomentNamesOneMessageOrCountsSeveral() {
        XCTAssertNil(missedNotificationMoment([]))
        XCTAssertEqual(missedNotificationMoment([("WhatsApp", "Jana")]).map { "\($0.app)|\($0.sender)" }, "WhatsApp|Jana")
        XCTAssertEqual(missedNotificationMoment([("WhatsApp", "Jana"), ("WhatsApp", "Petr")]).map { "\($0.app)|\($0.sender)" },
                       "WhatsApp|2 while away")
        XCTAssertEqual(missedNotificationMoment([("WhatsApp", "Jana"), ("Gmail", "Petr"), ("Gmail", "Eva")]).map { "\($0.app)|\($0.sender)" },
                       "Phone|3 while away")
    }
}
