import Foundation
import XCTest
@testable import TelunMac

/// S-1 on the RECOVERY path (the revocation record was lost): the per-device grants go with the pins, and also for ids that have grants but no pin. Deterministic simulation
/// over a fake Keychain; nothing here proves what the real Keychain or the preferences daemon do across a crash.
final class TrustRecoveryPurgeTests: XCTestCase {
    private let marker = "revocation-expected-v1", trustAccount = "trusted-devices-v1"
    private let key = Data(repeating: 1, count: 65).base64EncodedString()

    private final class PurgeLog { var ids: [String] = [] }

    /// Two pins and a marker, but no revocation record (a partial restore): the registry is locked `revocationsUnreadable`.
    private func lostRegistry(_ service: String, pins: [String], log: PurgeLog, withState: Set<String> = []) -> MacTrustRegistry {
        let keychain = FakeKeychain()
        let first = MacTrustRegistry(service: service, migrating: [], revocations: nil, keychain: keychain)
        for id in pins {
            XCTAssertEqual(first.replacePin(deviceID: id, expected: .absent, identityKey: Data("key-\(id)".utf8).base64EncodedString(), name: "P", verifiedPlatform: "android", at: Date()), .created(deviceID: id))   // one key per device (S-3)
        }
        let restored = FakeKeychain()
        restored.seed(keychain.raw(service: service, account: trustAccount)!, service: service, account: trustAccount)
        restored.seed(Data("1".utf8), service: service, account: marker)
        let lost = MacTrustRegistry(service: service, migrating: [], revocations: nil, keychain: restored,
                                    devicePurge: { log.ids.append($0) }, devicesWithState: { withState })
        XCTAssertEqual(lost.lock, .revocationsUnreadable)
        return lost
    }

    func testRecoveryPurgesTheGrantsOfEveryPinnedDevice() {
        let a = UUID().uuidString.lowercased(), b = UUID().uuidString.lowercased(), log = PurgeLog()
        let registry = lostRegistry("dev.telun.tests.s1.pinned", pins: [a, b], log: log)
        XCTAssertEqual(registry.recoverLostRevocations(), .completed(removedIDs: [a, b]))
        XCTAssertEqual(Set(log.ids), [a, b], "recovery is never weaker than Forget: grants go with the pins")
        XCTAssertNil(registry.lock)
    }

    func testRecoveryAlsoPurgesADeviceThatHasGrantsButNoPin() {
        let a = UUID().uuidString.lowercased(), ghost = UUID().uuidString.lowercased(), log = PurgeLog()
        let registry = lostRegistry("dev.telun.tests.s1.ghost", pins: [a], log: log, withState: [ghost])
        XCTAssertEqual(registry.recoverLostRevocations(), .completed(removedIDs: [a, ghost]),
                       "the caller resets the other state and ends the sessions of the grant-only id too")
        XCTAssertEqual(Set(log.ids), [a, ghost])
    }

    func testARepeatedRecoveryPurgesNothingAgain() {
        let a = UUID().uuidString.lowercased(), log = PurgeLog()
        let registry = lostRegistry("dev.telun.tests.s1.idempotent", pins: [a], log: log)
        _ = registry.recoverLostRevocations()
        let after = log.ids
        XCTAssertEqual(registry.recoverLostRevocations(), .notRecovered)
        XCTAssertEqual(log.ids, after, "recovery needs the lock it recovers from: a second call changes nothing")
    }

    func testATransientReadFailureBeforeRecoveryPurgesNothing() {
        let a = UUID().uuidString.lowercased(), ghost = UUID().uuidString.lowercased(), log = PurgeLog()
        let service = "dev.telun.tests.s1.transient"
        let keychain = FakeKeychain()
        let first = MacTrustRegistry(service: service, migrating: [], revocations: nil, keychain: keychain)
        _ = first.replacePin(deviceID: a, expected: .absent, identityKey: key, name: "P", verifiedPlatform: "android", at: Date())
        keychain.seed(Data("1".utf8), service: service, account: marker)
        keychain.readFailure = errSecInteractionNotAllowed
        let locked = MacTrustRegistry(service: service, migrating: [], revocations: nil, keychain: keychain,
                                      devicePurge: { log.ids.append($0) }, devicesWithState: { [ghost] })
        XCTAssertNotNil(locked.lock)
        XCTAssertEqual(locked.recoverLostRevocations(), .notRecovered)
        XCTAssertTrue(log.ids.isEmpty, "a read failure is not evidence of a loss: no grant is deleted on a guess")
    }

    func testDeviceIDsWithGrantsFindsEveryFeatureAndIgnoresOtherSettings() {
        let suite = "dev.telun.tests.s1.grants.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = UUID().uuidString.lowercased(), b = UUID().uuidString.uppercased()
        defaults.set(true, forKey: "settings.device.\(a).kvm_input")
        defaults.set(true, forKey: "settings.device.\(a).some_removed_feature")
        defaults.set(false, forKey: "settings.device.\(b).clipboard")
        defaults.set("x", forKey: "settings.routing.preferredDeviceID")
        defaults.set(true, forKey: "unrelated")
        XCTAssertEqual(MacTrustRegistry.deviceIDsWithGrants(in: defaults), [a, b])
    }
}
