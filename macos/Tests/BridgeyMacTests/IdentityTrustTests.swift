import XCTest
@testable import BridgeyMac

/// A pin never changes over the network: nothing a peer sends can make this device prompt for,
/// verify or accept another key for a paired deviceId (security milestone: N1-N3).
final class IdentityTrustTests: XCTestCase {
    private let phone = "11111111-1111-4111-8111-111111111111"
    private let other = "22222222-2222-4222-8222-222222222222"

    private func makeRegistry() -> DeviceRegistry {
        let trust = MacTrustRegistry(service: "dev.bridgey.tests.trust.\(UUID().uuidString)", migrating: [])
        addTeardownBlock { trust.deleteStorageForTesting() }
        return DeviceRegistry(trust: trust)
    }

    private func key(_ seed: String) -> String { Data("identity-\(seed)".utf8).base64EncodedString() }

    private func decide(_ registry: DeviceRegistry, session: String, confirm: String, key presented: String,
                        authenticated: Bool = true) -> ConfirmOutcome {
        ConfirmGate.decide(sessionDeviceID: session, confirmDeviceID: confirm,
                           evaluation: registry.evaluate(deviceID: confirm, identityKey: presented), authenticated: authenticated)
    }

    func testATrustedDeviceWithItsPinnedKeyReconnects() {
        let registry = makeRegistry()
        registry.remember(deviceID: phone, name: "Phone", identityKey: key("phone"))
        XCTAssertEqual(decide(registry, session: phone, confirm: phone, key: key("phone")), .accept)
        XCTAssertEqual(registry.identityKey(for: phone), key("phone"))
    }

    func testTheSameDeviceIDWithAnotherKeyIsBlockedAndThePinStays() {
        let registry = makeRegistry()
        registry.remember(deviceID: phone, name: "Phone", identityKey: key("phone"))
        XCTAssertEqual(decide(registry, session: phone, confirm: phone, key: key("attacker")), .blocked)
        XCTAssertFalse(registry.remember(deviceID: phone, name: "Phone", identityKey: key("attacker")), "never rebound")
        XCTAssertEqual(registry.identityKey(for: phone), key("phone"))
    }

    func testABlockedDeviceStaysBlockedHoweverOftenItTries() {
        // No state a peer can create (repeated attempts, cancels, flags) turns a mismatch into anything
        // but a block: there is no input to ConfirmGate besides the session, the pin and the signature.
        let registry = makeRegistry()
        registry.remember(deviceID: phone, name: "Phone", identityKey: key("phone"))
        for _ in 0..<5 {
            XCTAssertEqual(decide(registry, session: phone, confirm: phone, key: key("attacker")), .blocked)
        }
        XCTAssertEqual(registry.identityKey(for: phone), key("phone"))
    }

    func testAnUnauthenticatedConfirmRecordsNothing() {
        let registry = makeRegistry()
        registry.remember(deviceID: phone, name: "Phone", identityKey: key("phone"))
        XCTAssertEqual(decide(registry, session: phone, confirm: phone, key: key("attacker"), authenticated: false), .reject)
        XCTAssertEqual(decide(registry, session: phone, confirm: phone, key: key("phone"), authenticated: false), .reject)
    }

    func testAConfirmNamingAnotherDeviceCannotBlockOrPinIt() {
        // N2: a session identified as `other` sends a confirm naming the paired phone.
        let registry = makeRegistry()
        registry.remember(deviceID: phone, name: "Phone", identityKey: key("phone"))
        XCTAssertEqual(decide(registry, session: other, confirm: phone, key: key("attacker")), .reject)
        XCTAssertEqual(decide(registry, session: other, confirm: phone, key: key("phone")), .reject)
        XCTAssertEqual(registry.identityKey(for: phone), key("phone"))
        XCTAssertNil(registry.identityKey(for: other), "and nothing is pinned for the session's device")
    }

    func testAForgetRacingAPairedReconnectNeverPinsTheKeyItPresents() {
        // QR review 2 N1: confirmed automatically as paired, then the user forgot the device.
        let registry = makeRegistry()
        XCTAssertEqual(ConfirmGate.decide(sessionDeviceID: phone, confirmDeviceID: phone,
                                          evaluation: registry.evaluate(deviceID: phone, identityKey: key("any")),
                                          authenticated: true), .reject)
    }

    func testALegacyConfirmNeverCreatesAPairing() {
        // QR Pairing v1 §8.2: new pairings exist only over QR; an unknown device is always rejected.
        XCTAssertEqual(decide(makeRegistry(), session: phone, confirm: phone, key: key("phone")), .reject)
    }

    func testForgetIsTheOnlyWayToPairADeviceWithAnotherKey() {
        let registry = makeRegistry()
        registry.remember(deviceID: phone, name: "Phone", identityKey: key("phone"))
        registry.forget(phone)
        XCTAssertEqual(decide(registry, session: phone, confirm: phone, key: key("new")), .reject,
                       "after Forget the new key comes only over QR (§8.2)")
        XCTAssertTrue(registry.remember(deviceID: phone, name: "Phone", identityKey: key("new")), "the QR write")
    }

    func testOlderReverificationFieldsAreIgnored() throws {
        // The earlier re-verification flag and cancel status are not part of the protocol any more.
        let json = #"{"kind":"pairing.offer","sessionId":"s","deviceId":"d","publicKey":"k","reverify":true}"#
        let message = try JSONDecoder().decode(PairingMessage.self, from: Data(json.utf8))
        XCTAssertEqual(message.kind, "pairing.offer")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(message), as: UTF8.self).contains("reverify"))
    }

    // MARK: - PairingAgreement (a code only when the pairing is new on both devices)

    func testACodeIsShownOnlyWhenThePairingIsNewOnBothDevices() {
        XCTAssertEqual(PairingAgreement.decide(pinnedHere: false, peerSaysPaired: false), .newPairing)
        XCTAssertEqual(PairingAgreement.decide(pinnedHere: true, peerSaysPaired: true), .reconnect)
        // One side reset or forgot: neither side shows a code it cannot compare, nobody auto-confirms.
        XCTAssertEqual(PairingAgreement.decide(pinnedHere: true, peerSaysPaired: false), .forgottenThere)
        XCTAssertEqual(PairingAgreement.decide(pinnedHere: false, peerSaysPaired: true), .stillPairedThere)
        // Older builds declare nothing: today's behaviour.
        XCTAssertEqual(PairingAgreement.decide(pinnedHere: true, peerSaysPaired: nil), .reconnect)
        XCTAssertEqual(PairingAgreement.decide(pinnedHere: false, peerSaysPaired: nil), .newPairing)
    }

    func testThePairedDeclarationTravelsOnlyWhenSet() throws {
        let plain = try JSONEncoder().encode(PairingMessage(kind: "pairing.offer", sessionId: "s"))
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("paired"))
        let declared = try JSONEncoder().encode(PairingMessage(kind: "pairing.offer", sessionId: "s", paired: false))
        XCTAssertEqual(try JSONDecoder().decode(PairingMessage.self, from: declared).paired, false)
    }

    // MARK: - CompletionGate (connected only after the device's feature state; UX only)

    func testAVerifiedSessionIsHeldUntilTheDevicesFeatureState() {
        var gate = CompletionGate()
        XCTAssertEqual(gate.bothConfirmed(), .hold)
        XCTAssertEqual(gate.bothConfirmed(), .none, "a second confirm event does not hold twice")
        XCTAssertTrue(gate.peerFeatureState())
        XCTAssertEqual(gate.bothConfirmed(), .complete)
        XCTAssertEqual(gate.bothConfirmed(), .none, "completes once")
    }

    func testAFeatureStateBeforeTheHoldIsNotLost() {
        var gate = CompletionGate()
        XCTAssertFalse(gate.peerFeatureState(), "nothing held yet")
        XCTAssertEqual(gate.bothConfirmed(), .complete)
    }

    func testTheGraceReleasesOnlyAHeldSessionOnce() {
        var gate = CompletionGate()
        XCTAssertFalse(gate.graceExpired())
        XCTAssertEqual(gate.bothConfirmed(), .hold)
        XCTAssertTrue(gate.graceExpired())
        XCTAssertFalse(gate.graceExpired())
        XCTAssertFalse(gate.peerFeatureState(), "a late feature state releases nothing again")
        XCTAssertEqual(gate.bothConfirmed(), .complete)
    }
}
