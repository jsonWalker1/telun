import XCTest
@testable import BridgeyMac

/// A pin never changes over the network: the registry never rebinds a paired deviceId to another key, and Forget followed by a QR
/// pin write is the only way to another key (security milestone N1-N3). Since TLS step 5 the transport-side checks are tls.auth's
/// (TlsAuthorizationBoundaryTests); these are the registry invariants underneath both.
final class IdentityTrustTests: XCTestCase {
    private let phone = "11111111-1111-4111-8111-111111111111"
    private let other = "22222222-2222-4222-8222-222222222222"

    private func makeRegistry() -> DeviceRegistry {
        let trust = MacTrustRegistry(service: "dev.bridgey.tests.trust.\(UUID().uuidString)", migrating: [])
        addTeardownBlock { trust.deleteStorageForTesting() }
        return DeviceRegistry(trust: trust)
    }

    private func key(_ seed: String) -> String { Data("identity-\(seed)".utf8).base64EncodedString() }

    func testATrustedDeviceWithItsPinnedKeyIsTrusted() {
        let registry = makeRegistry()
        registry.remember(deviceID: phone, name: "Phone", identityKey: key("phone"))
        XCTAssertEqual(registry.evaluate(deviceID: phone, identityKey: key("phone")), .trusted)
        XCTAssertEqual(registry.evaluate(deviceID: other, identityKey: key("phone")), .unknown)
    }

    func testTheSameDeviceIDWithAnotherKeyIsAMismatchAndThePinStays() {
        let registry = makeRegistry()
        registry.remember(deviceID: phone, name: "Phone", identityKey: key("phone"))
        for _ in 0..<5 {
            XCTAssertEqual(registry.evaluate(deviceID: phone, identityKey: key("attacker")), .identityMismatch)
            XCTAssertFalse(registry.remember(deviceID: phone, name: "Phone", identityKey: key("attacker")), "never rebound")
        }
        XCTAssertEqual(registry.identityKey(for: phone), key("phone"))
    }

    func testForgetIsTheOnlyWayToPairADeviceWithAnotherKey() {
        let registry = makeRegistry()
        registry.remember(deviceID: phone, name: "Phone", identityKey: key("phone"))
        registry.forget(phone)
        XCTAssertEqual(registry.evaluate(deviceID: phone, identityKey: key("new")), .unknown)
        XCTAssertEqual(registry.replacePin(deviceID: phone, expected: .absent, identityKey: key("new"), name: "Phone", verifiedPlatform: "android"),
                       .created(deviceID: phone), "the QR write")
        XCTAssertEqual(registry.identityKey(for: phone), key("new"))
    }

    func testOlderHandshakeFieldsAreIgnoredByTheMessageDecoder() throws {
        // Fields of the removed V1 handshake (paired, reverify) are not part of the protocol: decoding drops them.
        let json = #"{"kind":"heartbeat.ping","sessionId":"s","reverify":true}"#
        let message = try JSONDecoder().decode(PairingMessage.self, from: Data(json.utf8))
        XCTAssertEqual(message.kind, "heartbeat.ping")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(message), as: UTF8.self).contains("reverify"))
    }
}
