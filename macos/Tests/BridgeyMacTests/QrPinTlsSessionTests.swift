#if DEBUG   // uses the DEBUG-only test seam of the registry; compiled out of release test runs
import CryptoKit
import Foundation
import TelunTlsAuth
import XCTest
@testable import BridgeyMac

/// QR replace against a live TLS session: the real `DeviceRegistry.commitQrPin` (what QR Accept calls) wired to the real TlsConnectionRegistry.
/// Every successful pin write (created, refreshed, replaced) ends the phone's sessions in the same step; a refused write ends nothing. Mirrors Android's QrPinTlsSessionTest.
final class QrPinTlsSessionTests: XCTestCase {
    private let low = "00000000-0000-4000-8000-000000000001"
    private let phone = "abcdefab-1111-4aaa-8bbb-cccccccccccc"
    private let ownKey = P256.Signing.PrivateKey().publicKey.x963Representation
    private let phoneKey = P256.Signing.PrivateKey()
    private let otherKey = P256.Signing.PrivateKey()

    private final class Channel: TlsAuthenticatedChannel {
        let peerDeviceID: String, peerIdentityKey: Data
        var connectionID = Data()
        private(set) var closes = 0
        init(peer: String, key: Data) { peerDeviceID = peer; peerIdentityKey = key }
        func send(_ payload: Data) {}
        func setReceiver(_ handler: @escaping (Data) -> Void) {}
        func onClosed(_ handler: @escaping () -> Void) {}
        func close() { closes += 1 }
    }
    private final class Store: TlsRotationStore {
        func markerState() -> TlsRotationMarkerState { .none }
        func markRotating(oldPublicKey: Data?) -> Bool { true }
        func clearMarker() -> Bool { true }
    }

    private final class World {
        let trust = MacTrustRegistry(service: "dev.bridgey.tests.qrpintls", migrating: [], revocations: nil, keychain: FakeKeychain())
        let devices: DeviceRegistry
        let registry: TlsConnectionRegistry
        init(low: String, ownKey: Data) {
            devices = DeviceRegistry(trust: trust)
            let lifecycle = TlsIdentityLifecycle(read: { .present(ownKey) }, store: Store())
            let trust = self.trust
            registry = TlsConnectionRegistry(environment: .init(localDeviceID: low, pins: TlsPinDirectory(trust: trust), revocations: TlsRevocationView(trust: trust),
                                                                  identity: lifecycle, trustGeneration: { trust.trustGeneration(of: $0) }))
        }
    }

    private func key(_ k: P256.Signing.PrivateKey) -> String { k.publicKey.x963Representation.base64EncodedString() }
    private func write(_ expected: P256.Signing.PrivateKey?, _ k: P256.Signing.PrivateKey) -> QrPinWrite {
        QrPinWrite(deviceID: phone, expected: expected.map { .key(key($0)) } ?? .absent, identityKey: key(k), name: "Phone", verifiedPlatform: "android")
    }
    private func world() -> World {
        let w = World(low: low, ownKey: ownKey)
        XCTAssertEqual(w.devices.commitQrPin(write(nil, phoneKey), endingSessionsIn: w.registry), .created(deviceID: phone))
        return w
    }
    private func session(_ w: World, _ k: P256.Signing.PrivateKey? = nil) throws -> (TlsSession, Channel) {
        let id = w.registry.beginAttempt(initiatedLocally: false, expectedPeer: nil, identityKey: ownKey) { _ in }
        XCTAssertTrue(w.registry.markAuthenticating(id))
        let channel = Channel(peer: phone, key: (k ?? phoneKey).publicKey.x963Representation)
        return (try XCTUnwrap(w.registry.registerForTesting(id, channel: channel)), channel)
    }

    func testAReplacedPinEndsTheLiveSessionOfTheOldKey() throws {
        let w = world()
        let (session, channel) = try session(w)
        XCTAssertTrue(session.isUsable)
        XCTAssertEqual(w.devices.commitQrPin(write(phoneKey, otherKey), endingSessionsIn: w.registry), .replaced(deviceID: phone))
        XCTAssertFalse(session.isUsable)
        XCTAssertEqual(channel.closes, 1, "the channel is closed by the write, not only refused at the next use")
        XCTAssertTrue(try self.session(w, otherKey).0.isUsable, "the new key can connect")
    }

    func testARefreshWithTheSameKeyAlsoEndsTheLiveSession() throws {
        let w = world()
        let (session, channel) = try session(w)
        XCTAssertEqual(w.devices.commitQrPin(write(phoneKey, phoneKey), endingSessionsIn: w.registry), .refreshed(deviceID: phone))
        XCTAssertFalse(session.isUsable)
        XCTAssertEqual(channel.closes, 1)
        XCTAssertTrue(try self.session(w).0.isUsable, "it connects again at once")
    }

    func testARefusedWriteEndsNothing() throws {
        let w = world()
        let (session, channel) = try session(w)
        XCTAssertEqual(w.devices.commitQrPin(write(otherKey, otherKey), endingSessionsIn: w.registry), .failed)
        XCTAssertTrue(session.isUsable)
        XCTAssertEqual(channel.closes, 0)
    }
}
#endif
