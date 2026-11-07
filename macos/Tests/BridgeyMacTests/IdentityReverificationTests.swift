import XCTest
@testable import BridgeyMac

final class IdentityReverificationTests: XCTestCase {
    private let phone = "11111111-1111-4111-8111-111111111111"
    private let other = "22222222-2222-4222-8222-222222222222"

    private func makeRegistry() -> DeviceRegistry {
        let trust = MacTrustRegistry(service: "dev.bridgey.tests.reverification.\(UUID().uuidString)", migrating: [])
        addTeardownBlock { trust.deleteStorageForTesting() }
        return DeviceRegistry(trust: trust)
    }

    private func key(_ seed: String) -> String { Data("identity-\(seed)".utf8).base64EncodedString() }

    func testAChangedKeyIsRefusedAndNeverReplacedWithoutTheUsersRequest() {
        let reverification = IdentityReverification()
        XCTAssertEqual(reverification.decide(.identityMismatch, deviceID: phone), .reject)
        reverification.keyRefused(phone)
        XCTAssertEqual(reverification.decide(.identityMismatch, deviceID: phone), .reject, "a mismatch alone never replaces a pin")
        XCTAssertFalse(reverification.requiresCode(phone), "and never shows a code on its own")
        XCTAssertEqual(reverification.pending.map(\.deviceID), [phone])
        XCTAssertEqual(reverification.pending.map(\.waiting), [false])
    }

    func testOnlyARefusedDeviceCanBeVerifiedWithTheCode() {
        // The trap the UX review found: verifying from the side that still trusts the device can
        // never succeed, because the pin that must change lives on the other side.
        let reverification = IdentityReverification()
        XCTAssertFalse(reverification.requestVerification(phone))
        XCTAssertFalse(reverification.requiresCode(phone))
        reverification.keyRefused(phone)
        XCTAssertTrue(reverification.requestVerification(phone))
        XCTAssertTrue(reverification.requiresCode(phone))
        XCTAssertEqual(reverification.decide(.identityMismatch, deviceID: phone), .replaceAfterCode)
        XCTAssertEqual(reverification.decide(.identityMismatch, deviceID: other), .reject, "only that device")
        XCTAssertEqual(reverification.pending.map(\.waiting), [true])
    }

    func testCancelKeepsTheDeviceRefusedAndNotNowHidesItUntilRefusedAgain() {
        let reverification = IdentityReverification()
        reverification.keyRefused(phone)
        reverification.requestVerification(phone)
        reverification.cancelRequest(phone)
        XCTAssertEqual(reverification.decide(.identityMismatch, deviceID: phone), .reject)
        XCTAssertTrue(reverification.canVerify(phone))
        reverification.notNow(phone)
        XCTAssertTrue(reverification.pending.isEmpty)
        XCTAssertTrue(reverification.canVerify(phone), "still possible from Settings")
        reverification.verified(phone)
        reverification.keyRefused(phone)
        XCTAssertEqual(reverification.pending.map(\.deviceID), [phone], "a new refusal shows it again")
    }

    func testTheDeviceListStatusSaysWhereToVerify() {
        let reverification = IdentityReverification()
        XCTAssertNil(reverification.status(phone))
        reverification.refusedByPeer(phone)
        XCTAssertEqual(reverification.status(phone), .verifyOnPeer)
        XCTAssertFalse(reverification.canVerify(phone), "a hint from the peer never allows a replacement here")
        reverification.keyRefused(phone)
        XCTAssertEqual(reverification.status(phone), .verifyHere)
        reverification.verified(phone)
        XCTAssertEqual(reverification.status(phone), .verifyOnPeer, "verified here, still to be verified there")
        reverification.acceptedByPeer(phone)
        XCTAssertNil(reverification.status(phone))
        reverification.refusedByPeer(other)
        reverification.forget(other)
        XCTAssertNil(reverification.status(other))
    }

    func testTrustedAndNewPeersAreUnaffected() {
        let reverification = IdentityReverification()
        XCTAssertEqual(reverification.decide(.trusted, deviceID: phone), .accept)
        XCTAssertEqual(reverification.decide(.unknown, deviceID: phone), .accept)
    }

    func testVerifiedOrForgottenDevicesNeedNothing() {
        let reverification = IdentityReverification()
        reverification.keyRefused(phone)
        reverification.requestVerification(phone)
        reverification.verified(phone)
        XCTAssertFalse(reverification.canVerify(phone))
        XCTAssertFalse(reverification.requiresCode(phone))
        reverification.keyRefused(other)
        reverification.forget(other)
        XCTAssertTrue(reverification.pending.isEmpty)
    }

    func testAPeerThatConfirmsFasterThanAPersonCanCompareShowedNoCode() {
        let shown = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(IdentityReverification.confirmedWithoutComparing(codeShownAt: shown, peerConfirmedAt: shown.addingTimeInterval(0.05)),
                      "an automatic confirm arrives within milliseconds")
        XCTAssertTrue(IdentityReverification.confirmedWithoutComparing(codeShownAt: shown, peerConfirmedAt: shown.addingTimeInterval(1.49)))
        XCTAssertFalse(IdentityReverification.confirmedWithoutComparing(codeShownAt: shown, peerConfirmedAt: shown.addingTimeInterval(1.5)))
        XCTAssertFalse(IdentityReverification.confirmedWithoutComparing(codeShownAt: shown, peerConfirmedAt: shown.addingTimeInterval(20)))
    }

    func testOnlyAnExplicitReplaceRebindsAPinnedDeviceID() {
        let registry = makeRegistry()
        XCTAssertTrue(registry.remember(deviceID: phone, name: "Phone", identityKey: key("old")))
        XCTAssertFalse(registry.remember(deviceID: phone, name: "Phone", identityKey: key("new")), "remember never rebinds")
        XCTAssertEqual(registry.identityKey(for: phone), key("old"))
        XCTAssertTrue(registry.replaceIdentity(deviceID: phone, name: "Phone", identityKey: key("new")))
        XCTAssertEqual(registry.evaluate(deviceID: phone, identityKey: key("new")), .trusted)
        XCTAssertEqual(registry.evaluate(deviceID: phone, identityKey: key("old")), .identityMismatch)
    }

    func testReverifyFlagIsOmittedUnlessSet() throws {
        let plain = try JSONEncoder().encode(PairingMessage(kind: "pairing.offer", sessionId: "s"))
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("reverify"))
        let flagged = try JSONEncoder().encode(PairingMessage(kind: "pairing.offer", sessionId: "s", reverify: true))
        XCTAssertEqual(try JSONDecoder().decode(PairingMessage.self, from: flagged).reverify, true)
    }
}
