import Foundation
import Security
import XCTest
@testable import TelunMac

/// N4 final corrections F1–F3. Everything here uses `FakeKeychain` or in-memory stubs (the boundary), so it proves
/// the decisions of the registry and its consumers, not what the real Keychain reports when it is locked.
final class UnreadableTrustConsumersTests: XCTestCase {
    private let service = "dev.telun.tests.f123"
    private let account = "trusted-devices-v1"
    private let keyA = Data(repeating: 1, count: 65).base64EncodedString()
    private let keyB = Data(repeating: 2, count: 65).base64EncodedString()
    private let a = UUID().uuidString.lowercased()
    private let b = UUID().uuidString.lowercased()
    private let stranger = UUID().uuidString.lowercased()

    /// Counts reads; the first returns `first`, every later one would FAIL if it were attempted.
    private final class ScriptedRevocations: RevocationStoring {
        private(set) var reads = 0
        private(set) var completed: [String] = []
        let first: RevocationState
        init(first: RevocationState) { self.first = first }
        func read() -> RevocationState { reads += 1; return reads == 1 ? first : .unreadable }
        func begin(_ id: String) -> Bool { true }
        func complete(_ id: String) -> Bool { completed.append(id); return true }
    }

    private final class FailingBegin: RevocationStoring {
        func read() -> RevocationState { .empty }
        func begin(_ id: String) -> Bool { false }
        func complete(_ id: String) -> Bool { true }
    }

    private func blob(_ devices: [(String, String)]) throws -> Data {
        try JSONEncoder().encode(Dictionary(uniqueKeysWithValues: devices.map {
            ($0.0, MacTrustedDevice(id: $0.0, name: "Phone", identityKey: $0.1))
        }))
    }

    private func seeded() throws -> FakeKeychain {
        let keychain = FakeKeychain()
        keychain.seed(try blob([(a, keyA), (b, keyB)]), service: service, account: account)
        return keychain
    }

    private func suite() throws -> (UserDefaults, () -> Void) {
        let name = "dev.telun.tests.f123.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        return (defaults, { defaults.removePersistentDomain(forName: name) })
    }

    // MARK: - F1: an unreadable trust state is unknown, not empty

    func testKnownTrustedDeviceIDsIsNilWhileLockedAndTheSetOnceReadable() throws {
        let keychain = try seeded()
        keychain.readFailure = errSecInteractionNotAllowed
        let devices = DeviceRegistry(trust: MacTrustRegistry(service: service, migrating: [], revocations: ScriptedRevocations(first: .empty),
                                                              keychain: keychain))
        XCTAssertNil(devices.knownTrustedDeviceIDs, "unknown, not empty")
        XCTAssertTrue(devices.trustedDeviceIDs.isEmpty, "no pin is exposed")
        keychain.readFailure = nil
        XCTAssertTrue(devices.retryTrustLoad())
        XCTAssertEqual(devices.knownTrustedDeviceIDs, [a, b])
    }

    func testLinkCapabilitiesKeepsEveryRecordWhileTheTrustStateIsUnknownAndPrunesOnlyAfterRecovery() throws {
        let (defaults, cleanup) = try suite(); defer { cleanup() }
        let record = encodeLinkCapabilities(["clipboard": true])
        for id in [a, b, stranger] { defaults.set(record, forKey: LinkCapabilities.keyPrefix + id + LinkCapabilities.keySuffix) }

        // Locked: nil → nothing loaded, nothing deleted.
        let locked = LinkCapabilities(defaults: defaults, trustedDeviceIDs: nil)
        XCTAssertNil(locked.of(a))
        for id in [a, b, stranger] {
            XCTAssertNotNil(defaults.string(forKey: LinkCapabilities.keyPrefix + id + LinkCapabilities.keySuffix), "\(id) must survive")
        }

        // The real sequence: a locked registry, then recovery, then the deferred pass.
        let keychain = try seeded()
        keychain.readFailure = errSecInteractionNotAllowed
        let devices = DeviceRegistry(trust: MacTrustRegistry(service: service, migrating: [], revocations: ScriptedRevocations(first: .empty),
                                                              keychain: keychain))
        _ = LinkCapabilities(defaults: defaults, trustedDeviceIDs: devices.knownTrustedDeviceIDs)
        XCTAssertNotNil(defaults.string(forKey: LinkCapabilities.keyPrefix + a + LinkCapabilities.keySuffix), "still there while unreadable")
        keychain.readFailure = nil
        XCTAssertTrue(devices.retryTrustLoad())
        let recovered = LinkCapabilities(defaults: defaults, trustedDeviceIDs: devices.knownTrustedDeviceIDs)
        XCTAssertEqual(recovered.of(a), ["clipboard": true])
        XCTAssertEqual(recovered.of(b), ["clipboard": true])
        XCTAssertNil(defaults.string(forKey: LinkCapabilities.keyPrefix + stranger + LinkCapabilities.keySuffix),
                     "the record of a device that is genuinely not trusted is pruned once the state is known")
    }

    func testAnEmptyKnownSetStillPrunesBecauseThatIsAKnownNoTrustedDevice() throws {
        let (defaults, cleanup) = try suite(); defer { cleanup() }
        defaults.set(encodeLinkCapabilities(["clipboard": true]), forKey: LinkCapabilities.keyPrefix + a + LinkCapabilities.keySuffix)
        _ = LinkCapabilities(defaults: defaults, trustedDeviceIDs: [])
        XCTAssertNil(defaults.string(forKey: LinkCapabilities.keyPrefix + a + LinkCapabilities.keySuffix))
    }

    func testDismissIntentsAreKeptWhileTheTrustStateIsUnknownAndLoadedOnceKnown() throws {
        let (defaults, cleanup) = try suite(); defer { cleanup() }
        let store = DismissIntentStore(defaults: defaults)
        let intent = DismissIntent(identity: NotificationIdentity(deviceID: a, notificationID: String(repeating: "a", count: 64)), revision: 3,
                                   delivery: .pending, createdAt: Date())
        store.save([intent], for: a)
        let key = DismissIntentStore.keyPrefix + a + DismissIntentStore.keySuffix
        XCTAssertNotNil(defaults.string(forKey: key))

        XCTAssertTrue(store.load(trustedDeviceIDs: nil).isEmpty, "unknown trust returns nothing")
        XCTAssertNotNil(defaults.string(forKey: key), "…and deletes nothing")
        XCTAssertEqual(store.load(trustedDeviceIDs: [a]).map(\.identity), [intent.identity])
        XCTAssertTrue(store.load(trustedDeviceIDs: [b]).isEmpty)
        XCTAssertNil(defaults.string(forKey: key), "a device that is known not to be trusted is pruned")
    }

    @MainActor
    func testThePreferredDeviceMigrationIsNeitherRunNorMarkedDoneWhileTheTrustStateIsUnknown() {
        let defaults = UserDefaults.standard
        let migrated = "settings.routing.preferredMigrated", preferred = "settings.routing.preferredDeviceID"
        let saved = (defaults.object(forKey: migrated), defaults.object(forKey: preferred))
        defer {
            defaults.set(saved.0, forKey: migrated); defaults.set(saved.1, forKey: preferred)
            if saved.0 == nil { defaults.removeObject(forKey: migrated) }
            if saved.1 == nil { defaults.removeObject(forKey: preferred) }
        }
        defaults.removeObject(forKey: migrated); defaults.removeObject(forKey: preferred)
        let settings = TelunSettings()
        settings.migratePreferredDevice(trustedDeviceIDs: nil)
        XCTAssertNil(defaults.object(forKey: migrated), "not marked done")
        XCTAssertNil(settings.preferredDeviceID)
        settings.migratePreferredDevice(trustedDeviceIDs: [a])
        XCTAssertEqual(defaults.object(forKey: migrated) as? Bool, true, "runs once the state is known")
        XCTAssertEqual(settings.preferredDeviceID, a)
    }

    // MARK: - F2: one revocation snapshot per load

    func testTheRevocationRecordIsReadOncePerLoadAndAPendingRevocationCannotBeBypassed() throws {
        let keychain = try seeded()
        let revocations = ScriptedRevocations(first: .ids([a])) // every later read would be .unreadable
        let r = MacTrustRegistry(service: service, migrating: [], revocations: revocations, keychain: keychain)
        XCTAssertEqual(revocations.reads, 1, "exactly one read: finishPendingRemovals and the migration reuse the snapshot")
        XCTAssertNil(r.lock)
        XCTAssertNil(r.identityKey(for: a), "the forgotten device is not exposed")
        XCTAssertEqual(r.identityKey(for: b), keyB, "the unrelated pin is intact")
        XCTAssertEqual(revocations.completed, [a])
        let stored = try JSONDecoder().decode([String: MacTrustedDevice].self, from: try XCTUnwrap(keychain.raw(service: service, account: account)))
        XCTAssertEqual(Set(stored.keys), [b])
    }

    func testALegacyCopyOfAPendingDeviceIsNeverImportedAndIsDeleted() throws {
        let (defaults, cleanup) = try suite(); defer { cleanup() }
        defaults.set([a], forKey: "trustedDeviceIDs")
        defaults.set("A", forKey: "trusted.\(a).name")
        defaults.set(keyA, forKey: "trusted.\(a).identityKey")
        let revocations = ScriptedRevocations(first: .ids([a]))
        let r = MacTrustRegistry(service: service, migrating: [defaults], revocations: revocations, keychain: FakeKeychain())
        XCTAssertEqual(revocations.reads, 1)
        XCTAssertNil(r.identityKey(for: a))
        XCTAssertTrue(r.deviceIDs.isEmpty)
        XCTAssertNil(defaults.string(forKey: "trusted.\(a).identityKey"))
    }

    func testAnInitiallyUnreadableSnapshotFailsClosedWithOneReadAndNoWrite() throws {
        let keychain = try seeded()
        let revocations = ScriptedRevocations(first: .unreadable)
        let r = MacTrustRegistry(service: service, migrating: [], revocations: revocations, keychain: keychain)
        XCTAssertEqual(revocations.reads, 1)
        XCTAssertEqual(r.lock, .revocationsUnreadable)
        XCTAssertTrue(r.deviceIDs.isEmpty, "no pin is exposed")
        XCTAssertEqual(keychain.writes, 0)
        XCTAssertTrue(revocations.completed.isEmpty)
    }

    // MARK: - F3: a Forget failure is reported as what it was

    func testWhenTheTombstoneCannotBeWrittenNothingChangesTheDeviceStaysTrustedAndTheMessageSaysSo() throws {
        let keychain = try seeded()
        let r = MacTrustRegistry(service: service, migrating: [], revocations: FailingBegin(), keychain: keychain)
        let devices = DeviceRegistry(trust: r)
        let outcome = devices.forget(a)
        XCTAssertEqual(outcome, .notStarted)
        XCTAssertFalse(outcome.tookEffect, "the device's state and session must not be reset")
        let message = try XCTUnwrap(outcome.message(deviceName: "Phone", productName: "Telun"))
        XCTAssertTrue(message.contains("Nothing was changed"), message)
        XCTAssertTrue(message.contains("connection status isn't known"), "it must say the connection status can be unknown: \(message)")
        XCTAssertTrue(message.contains("Try again once it is readable"), message)
        XCTAssertFalse(message.contains("can still connect"), "it must not claim the device can connect: \(message)")
        XCTAssertFalse(message.lowercased().contains("blocked"), "it must not claim the device is blocked: \(message)")
        // It really is still trusted, in memory and on disk, and the next discovery pass would dial it.
        XCTAssertEqual(devices.identityKey(for: a), keyA)
        XCTAssertEqual(keychain.writes, 0)
        let presence = [a: PeerPresence(deviceID: a, name: "Phone", platform: "android", deviceType: "phone", protocolVersion: 1,
                                        endpoints: [PeerEndpoint(serviceName: "s", host: "192.0.2.1", port: 42458)])]
        let targets = ReconnectPlanner.discoveryDialTargets(localDeviceID: "00000000-0000-0000-0000-000000000000",
                                                            trustedDeviceIDs: devices.trustedDeviceIDs, presence: presence,
                                                            isBusy: { _ in false })
        XCTAssertEqual(targets.map(\.deviceID), [a], "the message is truthful: it reconnects")
    }

    func testAnIncompleteForgetIsReportedAsBlockedAndTheDeviceIsNoLongerDialled() throws {
        let keychain = try seeded()
        let revocations = ScriptedRevocations(first: .empty)
        let r = MacTrustRegistry(service: service, migrating: [], persist: { _ in false }, revocations: revocations, keychain: keychain)
        let devices = DeviceRegistry(trust: r)
        let outcome = devices.forget(a)
        XCTAssertEqual(outcome, .incomplete)
        XCTAssertTrue(outcome.tookEffect)
        XCTAssertTrue(try XCTUnwrap(outcome.message(deviceName: "Phone", productName: "Telun")).contains("blocked"))
        XCTAssertNil(devices.identityKey(for: a))
        XCTAssertEqual(devices.identityKey(for: b), keyB)
        let presence = [a: PeerPresence(deviceID: a, name: "Phone", platform: "android", deviceType: "phone", protocolVersion: 1,
                                        endpoints: [PeerEndpoint(serviceName: "s", host: "192.0.2.1", port: 42458)])]
        XCTAssertTrue(ReconnectPlanner.discoveryDialTargets(localDeviceID: "00000000-0000-0000-0000-000000000000",
                                                            trustedDeviceIDs: devices.trustedDeviceIDs, presence: presence,
                                                            isBusy: { _ in false }).isEmpty)
    }

    func testACompletedForgetHasNothingToSay() throws {
        let r = MacTrustRegistry(service: service, migrating: [], revocations: ScriptedRevocations(first: .empty), keychain: try seeded())
        let outcome = DeviceRegistry(trust: r).forget(a)
        XCTAssertEqual(outcome, .completed)
        XCTAssertNil(outcome.message(deviceName: "Phone", productName: "Telun"))
    }
}
