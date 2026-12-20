import UserNotifications
import XCTest
@testable import BridgeyMac

final class NotificationCenterContentTests: XCTestCase {
    private let token = String(repeating: "a", count: 64)

    private func payload(id: String = "n1", callType: String? = nil, resync: Bool? = nil, conversation: String? = nil,
                         actions: [[String: Any]] = []) throws -> RemoteNotificationPayload {
        var json: [String: Any] = [
            "packageName": "com.chat", "applicationName": "Chat", "notificationId": id,
            "title": "Anna", "text": "Hello", "timestamp": 1, "actions": actions,
        ]
        if let callType { json["callType"] = callType }
        if let resync { json["resync"] = resync }
        if let conversation { json["conversationId"] = conversation }
        return try JSONDecoder().decode(RemoteNotificationPayload.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private func action(_ token: String, title: String = "Reply", reply: Bool = false) -> [String: Any] {
        ["actionToken": token, "title": title, "allowsReply": reply]
    }

    func testAMessageShowsAppSenderAndText() throws {
        let content = NotificationCenterContent.make(try payload(), deviceID: "d", alert: true, category: "c")
        XCTAssertEqual(content.title, "Chat")
        XCTAssertEqual(content.subtitle, "Anna")
        XCTAssertEqual(content.body, "Hello")
        XCTAssertEqual(content.categoryIdentifier, "c")
        XCTAssertEqual(content.threadIdentifier, remoteNotificationRequestIdentifier(deviceID: "d", notificationID: "n1"))
    }

    func testSilentUpdatesCarryNoSound() throws {
        XCTAssertNotNil(NotificationCenterContent.make(try payload(), deviceID: "d", alert: true, category: "c").sound)
        XCTAssertNil(NotificationCenterContent.make(try payload(), deviceID: "d", alert: false, category: "c").sound)
    }

    func testAResyncIsPassive() throws {
        let content = NotificationCenterContent.make(try payload(resync: true), deviceID: "d", alert: false, category: "c")
        XCTAssertEqual(content.interruptionLevel, .passive)
        XCTAssertEqual(content.userInfo["resync"] as? Bool, true)
    }

    func testTheClickCarriesWhatItNeeds() throws {
        let info = NotificationCenterContent.make(try payload(conversation: "conv"), deviceID: "d", alert: true, category: "c").userInfo
        XCTAssertEqual(info["androidPackage"] as? String, "com.chat")
        XCTAssertEqual(info["androidNotificationId"] as? String, "n1")
        XCTAssertEqual(info["androidDeviceId"] as? String, "d")
        XCTAssertEqual(info["androidConversationId"] as? String, "conv")
        XCTAssertNil(info["androidKind"])
    }

    func testAnOverlongConversationIdIsLeftOut() throws {
        let long = String(repeating: "x", count: 257)
        let info = NotificationCenterContent.make(try payload(conversation: long), deviceID: "d", alert: true, category: "c").userInfo
        XCTAssertNil(info["androidConversationId"])
    }

    func testOnlyWellFormedActionsSurviveAndAtMostFour() throws {
        let good = (0..<6).map { action(String(repeating: String($0), count: 64), title: "A\($0)") }
        let bad = [action("short"), action(token, title: ""), action(token, title: String(repeating: "t", count: 65))]
        XCTAssertEqual(NotificationCenterContent.actions(for: try payload(actions: bad + good)).count, 4)
        XCTAssertEqual(NotificationCenterContent.actions(for: try payload(actions: bad)).count, 0)
    }

    func testAReplyActionTakesText() throws {
        let actions = NotificationCenterContent.actions(for: try payload(actions: [action(token, reply: true)]))
        XCTAssertTrue(actions.first is UNTextInputNotificationAction)
    }

    func testWithoutButtonsThePlainCategoryIsUsed() throws {
        let book = NotificationCategoryBook(publish: { _ in })
        XCTAssertEqual(book.identifier(for: try payload(), deviceID: "d"), NotificationCenterContent.phoneCategory)
    }

    func testTheOldestButtonCategoriesGoFirstAndTheFixedOnesStay() throws {
        var published: Set<UNNotificationCategory> = []
        let book = NotificationCategoryBook(publish: { published = $0 })
        let fixed = UNNotificationCategory(identifier: "fixed", actions: [], intentIdentifiers: [], options: [])
        book.installFixed([fixed])
        var first = ""
        for n in 0...NotificationCategoryBook.maxDynamic {
            let id = book.identifier(for: try payload(id: "n\(n)", actions: [action(token)]), deviceID: "d")
            if n == 0 { first = id }
        }
        XCTAssertNil(book.category(withIdentifier: first))
        XCTAssertNotNil(book.category(withIdentifier: "fixed"))
        XCTAssertEqual(published.count, NotificationCategoryBook.maxDynamic + 1)
    }

    func testTheSameNotificationKeepsOneCategory() throws {
        let book = NotificationCategoryBook(publish: { _ in })
        let a = book.identifier(for: try payload(actions: [action(token)]), deviceID: "d")
        let b = book.identifier(for: try payload(actions: [action(token)]), deviceID: "d")
        XCTAssertEqual(a, b)
        XCTAssertNotNil(book.category(withIdentifier: a))
    }
}
