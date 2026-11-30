@testable import BridgeyMac
import XCTest

/// BRIDGEY NOTIFICATION++ RECONCILIATION: `notifications.sync` validation, multi-part assembly and
/// the stale-notification selection that drives removal.
final class NotificationSyncTests: XCTestCase {
    private func hexID(_ n: Int) -> String { String(format: "%064x", n) }
    private let phone = "android-device-1"
    private let otherPhone = "android-device-2"

    private func payload(_ ids: [String], syncId: String = "sync-1", part: Int = 1, parts: Int = 1, version: Int = 1) -> NotificationSyncPayload {
        NotificationSyncPayload(version: version, syncId: syncId, part: part, parts: parts, notificationIds: ids)
    }

    // Validation

    func testValidPayloadsIncludingEmptyAndFullParts() {
        XCTAssertTrue(isValidNotificationSyncPayload(payload([])))
        XCTAssertTrue(isValidNotificationSyncPayload(payload([hexID(1)])))
        XCTAssertTrue(isValidNotificationSyncPayload(payload((0..<256).map(hexID))))
    }

    func testRejectsMalformedPayloads() {
        XCTAssertFalse(isValidNotificationSyncPayload(payload((0..<257).map(hexID))))
        XCTAssertFalse(isValidNotificationSyncPayload(payload([hexID(1)], version: 2)))
        XCTAssertFalse(isValidNotificationSyncPayload(payload([], syncId: "")))
        XCTAssertFalse(isValidNotificationSyncPayload(payload([], part: 0)))
        XCTAssertFalse(isValidNotificationSyncPayload(payload([], part: 3, parts: 2)))
        XCTAssertFalse(isValidNotificationSyncPayload(payload([], parts: 33)))
        XCTAssertFalse(isValidNotificationSyncPayload(payload(["not-hex"])))
        XCTAssertFalse(isValidNotificationSyncPayload(payload([hexID(1).uppercased().replacingOccurrences(of: "0", with: "A")])))
        XCTAssertFalse(isValidNotificationSyncPayload(payload([String(hexID(1).dropLast())])))
    }

    // Assembly

    func testSinglePartSyncCompletesImmediately() {
        let assembler = NotificationSyncAssembler()
        XCTAssertEqual(assembler.add(payload([hexID(1)]), deviceID: phone), [hexID(1)])
        XCTAssertEqual(assembler.add(payload([], syncId: "sync-2"), deviceID: phone), [])
    }

    func testMultipartSyncCompletesOnlyWithEveryPartInAnyOrder() {
        let assembler = NotificationSyncAssembler()
        let first = (0..<256).map(hexID), second = (256..<512).map(hexID)
        XCTAssertNil(assembler.add(payload(second, part: 2, parts: 2), deviceID: phone))
        XCTAssertEqual(assembler.add(payload(first, part: 1, parts: 2), deviceID: phone), Set(first + second))
    }

    func testIncompleteSyncYieldsNothingAndIsSupersededByANewerSync() {
        let assembler = NotificationSyncAssembler()
        XCTAssertNil(assembler.add(payload([hexID(1)], syncId: "old", part: 1, parts: 2), deviceID: phone))
        XCTAssertEqual(assembler.add(payload([hexID(2)], syncId: "new"), deviceID: phone), [hexID(2)])
        // The old sync's missing part arriving late must not complete a mixed snapshot.
        XCTAssertNil(assembler.add(payload([hexID(3)], syncId: "old", part: 2, parts: 2), deviceID: phone))
    }

    func testPartsOfDifferentDevicesNeverMix() {
        let assembler = NotificationSyncAssembler()
        XCTAssertNil(assembler.add(payload([hexID(1)], part: 1, parts: 2), deviceID: phone))
        XCTAssertNil(assembler.add(payload([hexID(2)], part: 2, parts: 2), deviceID: otherPhone))
        XCTAssertEqual(assembler.add(payload([hexID(3)], part: 2, parts: 2), deviceID: phone), [hexID(1), hexID(3)])
    }

    // Mac reconciliation (the domain's complete snapshot, I1 / I4)

    private func domain(_ ids: [Int], device: String, into domain: inout NotificationDomain) {
        for n in ids {
            _ = domain.apply(.post(NotificationPost(
                identity: NotificationIdentity(deviceID: device, notificationID: hexID(n)), kind: .message,
                content: RemoteNotificationContent(packageName: "p", applicationName: "A", title: "t", text: "x", conversationID: nil),
                revision: 1, actions: [], hasSound: false, resync: false, missed: false, reachable: true)), now: Date())
        }
    }

    private func hidden(_ effects: [NotificationDomainEffect]) -> [NotificationIdentity] {
        effects.compactMap { if case .hide(let identity) = $0 { return identity } else { return nil } }
    }

    func testSyncOfARemovesBAndC() {
        var d = NotificationDomain()
        domain([1, 2, 3], device: phone, into: &d)
        XCTAssertEqual(hidden(d.apply(.snapshot(deviceID: phone, notificationIDs: [hexID(1)]), now: Date())).map(\.notificationID),
                       [hexID(2), hexID(3)])
    }

    func testEmptySyncRemovesEveryNotificationOfThatDevice() {
        var d = NotificationDomain()
        domain([1, 2, 3], device: phone, into: &d)
        XCTAssertEqual(hidden(d.apply(.snapshot(deviceID: phone, notificationIDs: []), now: Date())).count, 3)
    }

    func testIncompleteSyncRemovesNothing() {
        let assembler = NotificationSyncAssembler()
        let snapshot = assembler.add(payload([hexID(1)], part: 1, parts: 2), deviceID: phone)
        XCTAssertNil(snapshot) // nothing to apply, so no removal is ever computed
    }

    func testOtherDevicesAreNeverSelected() {
        var d = NotificationDomain()
        domain([1, 2], device: phone, into: &d)
        domain([1, 2], device: otherPhone, into: &d)
        XCTAssertEqual(Set(hidden(d.apply(.snapshot(deviceID: phone, notificationIDs: []), now: Date())).map(\.deviceID)), [phone])
        XCTAssertEqual(d.visibleReplicas.count, 2)
    }

    /// MD-9: the empty sync a phone sends to a Mac that is no longer its target removes exactly that
    /// phone's copies - never another phone's.
    func testEmptyCleanupSyncOfOnePhoneLeavesOtherDevicesUntouched() {
        let assembler = NotificationSyncAssembler()
        // Another phone's sync in progress is not disturbed by this phone's cleanup.
        XCTAssertNil(assembler.add(payload([hexID(7)], syncId: "other", part: 1, parts: 2), deviceID: otherPhone))
        let snapshot = assembler.add(payload([], syncId: "cleanup"), deviceID: phone)
        XCTAssertEqual(snapshot, [])
        var d = NotificationDomain()
        domain([1, 2], device: phone, into: &d)
        domain([1, 2], device: otherPhone, into: &d)
        XCTAssertEqual(hidden(d.apply(.snapshot(deviceID: phone, notificationIDs: snapshot!), now: Date())).count, 2)
        XCTAssertTrue(d.visibleReplicas.allSatisfy { $0.identity.deviceID == otherPhone })
        XCTAssertEqual(assembler.add(payload([hexID(8)], syncId: "other", part: 2, parts: 2), deviceID: otherPhone), [hexID(7), hexID(8)])
    }

    func testApplyingTheSameSyncTwiceIsHarmless() {
        var d = NotificationDomain()
        domain([1, 2, 3], device: phone, into: &d)
        XCTAssertEqual(hidden(d.apply(.snapshot(deviceID: phone, notificationIDs: [hexID(1)]), now: Date())).count, 2)
        XCTAssertEqual(d.apply(.snapshot(deviceID: phone, notificationIDs: [hexID(1)]), now: Date()), [])
    }

    // Silent resync payload decoding

    func testResyncFlagDecodesAndIsOptional() throws {
        let base = #"{"packageName":"p","applicationName":"A","notificationId":"n","title":"t","text":"x","timestamp":1"#
        let plain = try JSONDecoder().decode(RemoteNotificationPayload.self, from: Data((base + "}").utf8))
        let resync = try JSONDecoder().decode(RemoteNotificationPayload.self, from: Data((base + #","resync":true}"#).utf8))
        XCTAssertNil(plain.resync)
        XCTAssertEqual(resync.resync, true)
    }
}
