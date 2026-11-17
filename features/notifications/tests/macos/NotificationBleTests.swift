import XCTest
@testable import BridgeyMac

/// BLE CONTROL PLANE: one validation for notifications.post / .remove over TCP and BLE.
final class NotificationBleTests: XCTestCase {
    private func post(_ fields: [String: Any]) -> Data {
        var json: [String: Any] = [
            "packageName": "com.whatsapp", "applicationName": "WhatsApp", "notificationId": String(repeating: "a", count: 64),
            "title": "Karolína", "text": "Ahoj", "timestamp": 1, "actions": [] as [Any],
        ]
        fields.forEach { json[$0.key] = $0.value }
        return try! JSONSerialization.data(withJSONObject: json)
    }

    func testTheBleFormOfAPostParsesAndItsPaddingIsIgnored() {
        let payload = RemoteNotificationPayload.parse(post(["pad": String(repeating: " ", count: 700)]))
        XCTAssertEqual(payload?.title, "Karolína")
        XCTAssertEqual(payload?.text, "Ahoj")
        XCTAssertNil(payload?.applicationIcon)
        XCTAssertEqual(payload?.actions?.count, 0)
        XCTAssertNil(payload?.callType)
    }

    func testInvalidPostsAreRefusedTheSameWayOnBothTransports() {
        XCTAssertNil(RemoteNotificationPayload.parse(post(["packageName": ""])))
        XCTAssertNil(RemoteNotificationPayload.parse(post(["applicationName": ""])))
        XCTAssertNil(RemoteNotificationPayload.parse(post(["title": "", "text": ""])))
        XCTAssertNil(RemoteNotificationPayload.parse(post(["callType": "decline"])))
        XCTAssertNil(RemoteNotificationPayload.parse(Data("not json".utf8)))
        // A call post parses (TCP); the BLE receiver refuses any callType itself.
        XCTAssertEqual(RemoteNotificationPayload.parse(post(["callType": "incoming"]))?.callType, "incoming")
    }

    func testRemoveReferencesAreBoundedAndNonEmpty() {
        XCTAssertEqual(NotificationReferencePayload.parse(Data(#"{"notificationId":"abc"}"#.utf8))?.notificationId, "abc")
        XCTAssertNil(NotificationReferencePayload.parse(Data(#"{"notificationId":""}"#.utf8)))
        let long = String(repeating: "a", count: 513)
        XCTAssertNil(NotificationReferencePayload.parse(Data(#"{"notificationId":"\#(long)"}"#.utf8)))
    }

    func testABleSizedPostFitsTheLinkAndALargerOneIsNeverSent() {
        let fits = post(["pad": String(repeating: " ", count: 7_000)])
        XCTAssertLessThanOrEqual(fits.count, BleWire.maxMessagePlaintext)
        XCTAssertNotNil(BleWire.appMessage(kind: "notifications.post", plaintext: fits))
        XCTAssertNil(BleWire.appMessage(kind: "notifications.post", plaintext: Data(count: BleWire.maxMessagePlaintext + 1)))
    }
}
