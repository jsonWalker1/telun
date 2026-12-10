import Foundation
import Security
import XCTest
@testable import BridgeyMac

/// M-2: a failed Keychain read is never an empty registry. These tests use `FakeKeychain` (the boundary), so they
/// prove the registry's decisions; they do not prove what the real Keychain reports for a locked or corrupt file.
final class TrustReadFailureTests: XCTestCase {
    private let service = "dev.bridgey.tests.readfailure"
    private let account = "trusted-devices-v1"
    private let keyA = Data(repeating: 1, count: 65).base64EncodedString()
    private let keyB = Data(repeating: 2, count: 65).base64EncodedString()
    private let a = UUID().uuidString.lowercased()
    private let b = UUID().uuidString.lowercased()

    private final class Revocations: RevocationStoring {
        var state: RevocationState
        init(_ state: RevocationState = .empty) { self.state = state }
        func read() -> RevocationState { state }
        func begin(_ id: String) -> Bool {
            guard state != .unreadable else { return false }
            state = .ids(state.pendingIDs.union([id])); return true
        }
        func complete(_ id: String) -> Bool {
            guard state != .unreadable else { return false }
            let rest = state.pendingIDs.filter { !MacTrustRegistry.sameDevice($0, id) }
            state = rest.isEmpty ? .empty : .ids(Set(rest)); return true
        }
    }

    private func blob(_ devices: [(String, String, String)]) throws -> Data {
        let records = Dictionary(uniqueKeysWithValues: devices.map { ($0.0, MacTrustedDevice(id: $0.0, name: $0.1, identityKey: $0.2)) })
        return try JSONEncoder().encode(records)
    }

    private func seeded() throws -> FakeKeychain {
        let keychain = FakeKeychain()
        keychain.seed(try blob([(a, "A", keyA), (b, "B", keyB)]), service: service, account: account)
        return keychain
    }

    private func registry(_ keychain: FakeKeychain, _ revocations: RevocationStoring) -> MacTrustRegistry {
        MacTrustRegistry(service: service, migrating: [], revocations: revocations, keychain: keychain)
    }

    func testAnEmptyKeychainIsAnEstablishedEmptyRegistryNotALockedOne() {
        let r = registry(FakeKeychain(), Revocations())
        XCTAssertNil(r.lock)
        XCTAssertTrue(r.deviceIDs.isEmpty)
    }

    func testAFailedBlobReadWithAPendingTombstoneWritesNothingAndKeepsEveryOtherPin() throws {
        let keychain = try seeded()
        let original = keychain.raw(service: service, account: account)
        let revocations = Revocations(.ids([a]))
        keychain.readFailure = errSecInteractionNotAllowed
        let r = registry(keychain, revocations)

        XCTAssertEqual(r.lock, .trustUnreadable)
        XCTAssertTrue(r.deviceIDs.isEmpty, "no pin is exposed while trust cannot be established")
        XCTAssertNil(r.identityKey(for: b))
        XCTAssertEqual(keychain.writes, 0, "nothing was written")
        XCTAssertEqual(revocations.state, .ids([a]), "the tombstone is not completed on an unread registry")
        // Writes are refused, never performed on an empty dictionary.
        XCTAssertEqual(r.replacePin(deviceID: UUID().uuidString.lowercased(), expected: .absent, identityKey: keyA, name: "X",
                                    verifiedPlatform: "android", at: Date()), .failed)
        XCTAssertFalse(r.remember(deviceID: UUID().uuidString.lowercased(), name: "X", identityKey: keyA))
        XCTAssertFalse(r.remove(deviceID: UUID().uuidString.lowercased()), "reported incomplete: the blob cannot be rewritten")
        XCTAssertEqual(keychain.writes, 0)
        XCTAssertEqual(keychain.raw(service: service, account: account), original)

        // The Keychain becomes readable: recovery resumes, finishes the pending removal, keeps the other pin.
        keychain.readFailure = nil
        XCTAssertTrue(r.retryLoad())
        XCTAssertNil(r.lock)
        XCTAssertNil(r.identityKey(for: a), "the forgotten device is gone")
        XCTAssertEqual(r.identityKey(for: b), keyB, "the unrelated pin survived")
        XCTAssertEqual(revocations.state, .empty)
        let stored = try JSONDecoder().decode([String: MacTrustedDevice].self, from: try XCTUnwrap(keychain.raw(service: service, account: account)))
        XCTAssertEqual(Set(stored.keys), [b])
    }

    func testAForgetRequestedWhileLockedIsReportedIncompleteAndExecutedAfterRecovery() throws {
        let keychain = try seeded()
        let revocations = Revocations()
        keychain.readFailure = errSecInteractionNotAllowed
        let r = registry(keychain, revocations)
        XCTAssertFalse(r.remove(deviceID: b), "not removed yet: reported, not hidden")
        XCTAssertEqual(revocations.state, .ids([b]), "but the revocation is recorded")
        XCTAssertEqual(keychain.writes, 0)
        keychain.readFailure = nil
        XCTAssertTrue(r.retryLoad())
        XCTAssertNil(r.identityKey(for: b))
        XCTAssertEqual(r.identityKey(for: a), keyA, "only the requested device is removed")
        XCTAssertEqual(revocations.state, .empty)
    }

    func testAnUndecodableBlobLocksAndIsNeverOverwritten() throws {
        let keychain = FakeKeychain()
        let garbage = Data("not a registry".utf8)
        keychain.seed(garbage, service: service, account: account)
        let r = registry(keychain, Revocations(.ids([a])))
        XCTAssertEqual(r.lock, .trustUnreadable)
        XCTAssertFalse(r.remove(deviceID: a))
        XCTAssertEqual(keychain.raw(service: service, account: account), garbage)
        XCTAssertEqual(keychain.writes, 0)
    }

    func testAnUnreadableRevocationRecordLocksTheRegistryAndHidesEveryPin() throws {
        let keychain = try seeded()
        let revocations = Revocations(.unreadable)
        let r = registry(keychain, revocations)
        XCTAssertEqual(r.lock, .revocationsUnreadable)
        XCTAssertTrue(r.deviceIDs.isEmpty, "which devices were forgotten is unknown: none is trusted")
        XCTAssertEqual(keychain.writes, 0)
        XCTAssertEqual(r.replacePin(deviceID: a, expected: .key(keyA), identityKey: keyA, name: "A",
                                    verifiedPlatform: "android", at: Date()), .failed)
        revocations.state = .ids([a])
        XCTAssertTrue(r.retryLoad())
        XCTAssertNil(r.identityKey(for: a))
        XCTAssertEqual(r.identityKey(for: b), keyB)
    }

    func testTheRealStoreOverACorruptTombstoneItemLocksTheRegistry() throws {
        let keychain = try seeded()
        keychain.seed(Data("garbage".utf8), service: service + ".revoked", account: "revoked-devices-v1")
        let r = MacTrustRegistry(service: service, migrating: [], keychain: keychain) // default KeychainRevocationStore
        XCTAssertEqual(r.lock, .revocationsUnreadable)
        XCTAssertTrue(r.deviceIDs.isEmpty)
        XCTAssertEqual(keychain.writes, 0)
    }

    func testAuthenticationFailsClosedWhileTheTrustStateIsUnreadable() throws {
        let keychain = try seeded()
        keychain.readFailure = errSecInteractionNotAllowed
        let devices = DeviceRegistry(trust: registry(keychain, Revocations()))
        XCTAssertNotNil(devices.trustLock)
        XCTAssertTrue(devices.trustedDeviceIDs.isEmpty)
        XCTAssertEqual(devices.evaluate(deviceID: a, identityKey: keyA), .unknown, "a pinned key does not authenticate while unreadable")
        XCTAssertFalse(devices.remember(deviceID: a, name: "A", identityKey: keyA))
        keychain.readFailure = nil
        XCTAssertTrue(devices.retryTrustLoad())
        XCTAssertEqual(devices.evaluate(deviceID: a, identityKey: keyA), .trusted)
    }

    func testLegacyDefaultsAreNotImportedWhileLocked() throws {
        let suite = "dev.bridgey.tests.readfailure.defaults.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set([a], forKey: "trustedDeviceIDs")
        defaults.set("A", forKey: "trusted.\(a).name")
        defaults.set(keyA, forKey: "trusted.\(a).identityKey")
        let keychain = FakeKeychain()
        keychain.readFailure = errSecInteractionNotAllowed
        let r = MacTrustRegistry(service: service, migrating: [defaults], revocations: Revocations(), keychain: keychain)
        XCTAssertTrue(r.deviceIDs.isEmpty)
        XCTAssertEqual(keychain.writes, 0)
        XCTAssertNotNil(defaults.string(forKey: "trusted.\(a).identityKey"), "the legacy copy is left for a later successful load")
    }
}
