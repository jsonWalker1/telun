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

    func testTheStackIsTheDomainsVisibleMessagesNewestFirst() {
        func post(_ c: Character, _ device: String, _ revision: Int64, kind: RemoteNotificationKind = .message) -> NotificationDomainEvent {
            .post(NotificationPost(identity: NotificationIdentity(deviceID: device, notificationID: String(repeating: c, count: 64)), kind: kind,
                                   content: RemoteNotificationContent(packageName: "com.whatsapp", applicationName: "WhatsApp", title: "Jana",
                                                                      text: "t", conversationID: nil),
                                   revision: revision,
                                   actions: [RemoteNotificationAction(token: String(repeating: "e", count: 64), title: "Open", allowsReply: false)],
                                   hasSound: true, resync: false, missed: false, reachable: true))
        }
        var domain = NotificationDomain()
        let now = Date()
        [post("a", "a", 1_000), post("b", "a", 3_000), post("c", "b", 2_000), post("d", "a", 4_000, kind: .call)].forEach { _ = domain.apply($0, now: now) }
        _ = domain.apply(.dismiss([NotificationIdentity(deviceID: "a", notificationID: String(repeating: "b", count: 64))], reachable: []), now: now)
        _ = domain.apply(.routeLost(deviceID: "b"), now: now)
        let stack = NotificationStack(projecting: domain)
        // The dismissed one and the call are not in it; the phone's post time orders it.
        XCTAssertEqual(stack.items.map(\.notificationID.first), ["c", "a"])
        XCTAssertEqual(stack.items.map(\.presence), [.unverified, .confirmed])
        XCTAssertEqual(stack.items.last?.openToken, String(repeating: "e", count: 64))
        XCTAssertEqual(stack.items.first?.id, remoteNotificationRequestIdentifier(deviceID: "b", notificationID: String(repeating: "c", count: 64)))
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

    // MARK: TLN-0017: per phone

    func testSectionsKeepEachPhoneApartNewestPhoneFirst() {
        var stack = NotificationStack()
        stack.upsert(item("a", device: "huawei", at: 1))
        stack.upsert(item("b", device: "samsung", at: 2))
        stack.upsert(item("c", device: "huawei", at: 3))
        let sections = stack.sections(selected: nil)
        XCTAssertEqual(sections.map(\.deviceID), ["huawei", "samsung"])
        // Same app and sender on two phones: two groups, never one.
        XCTAssertEqual(sections[0].groups.count, 1)
        XCTAssertEqual(sections[0].count, 2)
        XCTAssertEqual(sections[1].count, 1)
    }

    func testTheSelectedPhoneComesFirstAndNothingIsHidden() {
        var stack = NotificationStack()
        stack.upsert(item("a", device: "samsung", at: 1))
        stack.upsert(item("b", device: "huawei", at: 2))
        XCTAssertEqual(stack.sections(selected: "samsung").map(\.deviceID), ["samsung", "huawei"])
        XCTAssertEqual(stack.sections(selected: "pixel").map(\.deviceID), ["huawei", "samsung"])
    }
}
