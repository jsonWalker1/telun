import XCTest
@testable import BridgeyMac

final class NotificationIdentityTests: XCTestCase {
    func testTheRequestIdentifierIsStableAndNamespacedByPhone() {
        let first = remoteNotificationRequestIdentifier(deviceID: "phone-a", notificationID: "n1")
        XCTAssertEqual(first, remoteNotificationRequestIdentifier(deviceID: "phone-a", notificationID: "n1"))
        XCTAssertNotEqual(first, remoteNotificationRequestIdentifier(deviceID: "phone-b", notificationID: "n1"))
        XCTAssertNotEqual(first, remoteNotificationRequestIdentifier(deviceID: "phone-a", notificationID: "n2"))
        XCTAssertTrue(first.hasPrefix("bridgey.android."))
    }

    func testTwoIdsCannotRunTogetherIntoAnother() {
        XCTAssertNotEqual(remoteNotificationRequestIdentifier(deviceID: "ab", notificationID: "c"),
                          remoteNotificationRequestIdentifier(deviceID: "a", notificationID: "bc"))
    }

    func testTheCategoryFollowsTheButtons() {
        func category(_ tokens: [String]) -> String {
            remoteNotificationCategoryIdentifier(deviceID: "a", notificationID: "n", actionTokens: tokens)
        }
        XCTAssertEqual(category(["x"]), category(["x"]))
        XCTAssertNotEqual(category(["x"]), category(["y"]))
        XCTAssertNotEqual(category(["x", "y"]), category(["y", "x"]))
        XCTAssertTrue(category([]).hasPrefix("bridgey.android.actions."))
    }

    func testOnlyABoundedPngIsAnIcon() {
        let png = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3])
        XCTAssertEqual(remoteNotificationIconData(png.base64EncodedString()), png)
        XCTAssertNil(remoteNotificationIconData(nil))
        XCTAssertNil(remoteNotificationIconData(""))
        XCTAssertNil(remoteNotificationIconData("%%%"))
        XCTAssertNil(remoteNotificationIconData(Data("not png".utf8).base64EncodedString()))
        let big = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) + Data(repeating: 0, count: maximumRemoteNotificationIconBytes)
        XCTAssertNil(remoteNotificationIconData(big.base64EncodedString()))
    }

    func testTheIconNameFollowsPackageAndContent() {
        let name = remoteNotificationIconFileName(packageName: "org.example", data: Data([1]))
        XCTAssertEqual(name, remoteNotificationIconFileName(packageName: "org.example", data: Data([1])))
        XCTAssertNotEqual(name, remoteNotificationIconFileName(packageName: "org.example", data: Data([2])))
        XCTAssertNotEqual(name, remoteNotificationIconFileName(packageName: "org.other", data: Data([1])))
        XCTAssertTrue(name.hasSuffix(".png"))
    }

    /// The system moves an attachment's file when a notification is added, so posts of one app's icon must not share a file.
    func testEveryPostGetsAFileOfItsOwn() {
        let shared = remoteNotificationIconFileName(packageName: "p", data: Data([1]))
        let a = remoteNotificationIconFileName(packageName: "p", data: Data([1]), uniqueSuffix: "one")
        let b = remoteNotificationIconFileName(packageName: "p", data: Data([1]), uniqueSuffix: "two")
        XCTAssertNotEqual(a, b)
        XCTAssertTrue(a.hasPrefix(String(shared.dropLast(".png".count))))
        XCTAssertTrue(a.hasSuffix(".png"))
    }
}
