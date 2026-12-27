import Foundation
import XCTest
@testable import TelunMac

/// N4: Forget is durable, ordered, idempotent and explicit about failure (macOS side). The Keychain blob holds
/// every pin and its metadata in one record, so the open problems here were the silent rollback of a failed
/// removal, the legacy `UserDefaults` copy a later launch re-imports, and per-device grants removed by a fixed
/// feature list. Restart tests use the real Keychain under a unique service name, as the migration test does.
final class DurableForgetTests: XCTestCase {
    private final class MemoryRevocations: RevocationStoring {
        private(set) var entries: Set<String> = []
        var failBegin = false
        func read() -> RevocationState { entries.isEmpty ? .empty : .ids(entries) }
        func begin(_ deviceID: String) -> Bool {
            if failBegin { return false }
            entries.insert(deviceID)
            return true
        }
        func complete(_ deviceID: String) -> Bool {
            entries = entries.filter { !MacTrustRegistry.sameDevice($0, deviceID) }
            return true
        }
    }

    private let keyA = Data(repeating: 1, count: 65).base64EncodedString()
    private let keyB = Data(repeating: 2, count: 65).base64EncodedString()

    private func newService() -> String { "dev.telun.tests.forget.\(UUID().uuidString)" }

    private func pin(_ registry: MacTrustRegistry, _ id: String, _ key: String, _ name: String) {
        XCTAssertEqual(registry.replacePin(deviceID: id, expected: .absent, identityKey: key, name: name,
                                           verifiedPlatform: "android", at: Date()), .created(deviceID: id))
    }

    func testForgetRemovesThePinFromTheKeychainAndClearsTheRevocation() {
        let service = newService(), revocations = MemoryRevocations()
        let id = UUID().uuidString.lowercased()
        let registry = MacTrustRegistry(service: service, migrating: [], revocations: revocations)
        defer { registry.deleteStorageForTesting() }
        pin(registry, id, keyA, "Pixel")

        XCTAssertTrue(registry.remove(deviceID: id))
        XCTAssertNil(registry.identityKey(for: id))
        XCTAssertTrue(revocations.entries.isEmpty)
        // What is stored, not only what this instance remembers.
        let reloaded = MacTrustRegistry(service: service, migrating: [], revocations: revocations)
        XCTAssertNil(reloaded.identityKey(for: id))
        XCTAssertTrue(reloaded.deviceIDs.isEmpty)
    }

    func testRepeatedForgetAndForgettingAnUnknownDeviceAreSafe() {
        let revocations = MemoryRevocations()
        let id = UUID().uuidString.lowercased()
        let registry = MacTrustRegistry(service: newService(), migrating: [], revocations: revocations)
        defer { registry.deleteStorageForTesting() }
        pin(registry, id, keyA, "Pixel")
        for _ in 0..<3 { XCTAssertTrue(registry.remove(deviceID: id)) }
        XCTAssertTrue(registry.remove(deviceID: UUID().uuidString.lowercased()))
        XCTAssertTrue(revocations.entries.isEmpty)
    }

    func testOtherPairedDevicesAreUnaffected() {
        let service = newService(), revocations = MemoryRevocations()
        let a = UUID().uuidString.lowercased(), b = UUID().uuidString.lowercased()
        let registry = MacTrustRegistry(service: service, migrating: [], revocations: revocations)
        defer { registry.deleteStorageForTesting() }
        pin(registry, a, keyA, "A")
        pin(registry, b, keyB, "B")
        XCTAssertTrue(registry.remove(deviceID: a))
        let reloaded = MacTrustRegistry(service: service, migrating: [], revocations: revocations)
        XCTAssertEqual(reloaded.deviceIDs, [b])
        XCTAssertEqual(reloaded.identityKey(for: b), keyB)
    }

    func testAnotherSpellingOfTheSameDeviceIdIsRemoved() {
        let revocations = MemoryRevocations()
        let id = UUID().uuidString.lowercased()
        let registry = MacTrustRegistry(service: newService(), migrating: [], revocations: revocations)
        defer { registry.deleteStorageForTesting() }
        pin(registry, id, keyA, "Pixel")
        XCTAssertTrue(registry.remove(deviceID: id.uppercased()))
        XCTAssertNil(registry.device(matchingUUIDOf: id))
    }

    func testAFailedKeychainWriteIsReportedKeepsTheDeviceUntrustedAndTheNextLaunchFinishesIt() {
        let service = newService(), revocations = MemoryRevocations()
        let id = UUID().uuidString.lowercased(), other = UUID().uuidString.lowercased()
        let first = MacTrustRegistry(service: service, migrating: [], revocations: revocations)
        defer { first.deleteStorageForTesting() }
        pin(first, id, keyA, "Pixel")
        pin(first, other, keyB, "Other")

        // A launch whose Keychain write fails (the pin stays in the Keychain).
        let failing = MacTrustRegistry(service: service, migrating: [], persist: { _ in false }, revocations: revocations)
        XCTAssertEqual(failing.identityKey(for: id), keyA)
        XCTAssertFalse(failing.remove(deviceID: id), "an incomplete Forget is reported, not hidden")
        // Never rolled back: this process no longer trusts the device, and nothing can pin it again meanwhile.
        XCTAssertNil(failing.identityKey(for: id))
        XCTAssertEqual(revocations.entries, [id])
        XCTAssertTrue(failing.isRevocationPending(id))
        XCTAssertEqual(failing.replacePin(deviceID: id, expected: .absent, identityKey: keyA, name: "Pixel",
                                          verifiedPlatform: "android", at: Date()), .failed)
        XCTAssertFalse(failing.remember(deviceID: id, name: "Pixel", identityKey: keyA))

        // The Keychain really still holds the pin (that is the defect the tombstone covers)…
        let rawView = MacTrustRegistry(service: service, migrating: [], persist: { _ in true },
                                       revocations: MemoryRevocations())
        XCTAssertEqual(rawView.identityKey(for: id), keyA)
        // …but the next launch, with the revocation entry, finishes the job before anything uses the pin.
        let restarted = MacTrustRegistry(service: service, migrating: [], revocations: revocations)
        XCTAssertNil(restarted.identityKey(for: id))
        XCTAssertTrue(revocations.entries.isEmpty)
        XCTAssertEqual(restarted.identityKey(for: other), keyB)
        let again = MacTrustRegistry(service: service, migrating: [], revocations: MemoryRevocations())
        XCTAssertNil(again.identityKey(for: id), "the removal reached the Keychain")
    }

    func testIfTheRevocationCannotBeRecordedNothingIsChanged() {
        let service = newService(), revocations = MemoryRevocations()
        let id = UUID().uuidString.lowercased()
        let registry = MacTrustRegistry(service: service, migrating: [], revocations: revocations)
        defer { registry.deleteStorageForTesting() }
        pin(registry, id, keyA, "Pixel")
        revocations.failBegin = true
        XCTAssertFalse(registry.remove(deviceID: id))
        XCTAssertEqual(registry.identityKey(for: id), keyA, "refused, not faked")
        XCTAssertEqual(MacTrustRegistry(service: service, migrating: [], revocations: MemoryRevocations()).identityKey(for: id), keyA)
    }

    func testTheLegacyDefaultsCopyIsNeverImportedAndCannotBringAForgottenDeviceBack() throws {
        let suite = "dev.telun.tests.forget.defaults.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = newService(), revocations = MemoryRevocations()
        let a = UUID().uuidString.lowercased(), b = UUID().uuidString.lowercased()
        func plantLegacy() {
            defaults.set([a, b], forKey: "trustedDeviceIDs")
            for (id, key) in [(a, keyA), (b, keyB)] {
                defaults.set("Phone", forKey: "trusted.\(id).name")
                defaults.set(key, forKey: "trusted.\(id).identityKey")
            }
        }
        plantLegacy()
        let registry = MacTrustRegistry(service: service, migrating: [defaults], revocations: revocations)
        defer { registry.deleteStorageForTesting() }
        XCTAssertTrue(registry.deviceIDs.isEmpty, "audit S-1: a copy in UserDefaults is never a pin")
        XCTAssertNil(defaults.string(forKey: "trusted.\(a).identityKey"), "and it is deleted")
        for (id, key) in [(a, keyA), (b, keyB)] {
            XCTAssertEqual(registry.replacePin(deviceID: id, expected: .absent, identityKey: key, name: "Phone", verifiedPlatform: "android", at: Date()), .created(deviceID: id))
        }
        plantLegacy() // an old plist restored
        XCTAssertTrue(registry.remove(deviceID: a))
        XCTAssertNil(defaults.string(forKey: "trusted.\(a).identityKey"))
        let reloaded = MacTrustRegistry(service: service, migrating: [defaults], revocations: revocations)
        XCTAssertEqual(reloaded.deviceIDs, [b], "the forgotten device is not back, the planted copy of the other one is not imported")
    }

    @MainActor
    func testSettingsRemoveEveryGrantOfTheDeviceIncludingOnesThisVersionDoesNotKnow() {
        let id = UUID().uuidString.lowercased(), other = UUID().uuidString.lowercased()
        let defaults = UserDefaults.standard
        let keys = ["settings.device.\(id).kvm_input", "settings.device.\(id).some_removed_feature",
                    "settings.device.\(id.uppercased()).remote_screen_share"]
        let otherKey = "settings.device.\(other).clipboard"
        keys.forEach { defaults.set(true, forKey: $0) }
        defaults.set(true, forKey: otherKey)
        defer { (keys + [otherKey]).forEach { defaults.removeObject(forKey: $0) } }
        let settings = TelunSettings()
        settings.removeDevice(id)
        keys.forEach { XCTAssertNil(defaults.object(forKey: $0), $0) }
        XCTAssertEqual(defaults.object(forKey: otherKey) as? Bool, true)
    }

    // MARK: - S-1: the per-device grants are part of the durable sequence (the entry stays until they are gone)

    /// A revocation store that can fail, and that is scripted to be unreadable.
    private final class FailingRevocations: RevocationStoring {
        private(set) var entries: Set<String> = []
        var failBegin = false, failComplete = false, unreadable = false
        func read() -> RevocationState { unreadable ? .unreadable : (entries.isEmpty ? .empty : .ids(entries)) }
        func begin(_ deviceID: String) -> Bool { if failBegin { return false }; entries.insert(deviceID); return true }
        func complete(_ deviceID: String) -> Bool {
            if failComplete { return false }
            entries = entries.filter { !MacTrustRegistry.sameDevice($0, deviceID) }
            return true
        }
    }

    /// Records each purge with the revocation entries that existed at that moment (the ORDER is what matters).
    private final class PurgeLog {
        private(set) var calls: [(id: String, entriesThen: Set<String>)] = []
        let revocations: FailingRevocations
        init(_ revocations: FailingRevocations) { self.revocations = revocations }
        func purge(_ id: String) { calls.append((id, revocations.entries)) }
        var ids: [String] { calls.map(\.id) }
    }

    private func registry(_ service: String, _ revocations: FailingRevocations, _ log: PurgeLog?, persist: ((Data) -> Bool)? = nil) -> MacTrustRegistry {
        MacTrustRegistry(service: service, migrating: [], persist: persist, revocations: revocations, devicePurge: log.map { l in { l.purge($0) } })
    }

    func testForgetPurgesTheGrantsWhileTheRevocationEntryStillExists() {
        let service = newService(), revocations = FailingRevocations(), log = PurgeLog(revocations)
        let id = UUID().uuidString.lowercased()
        let registry = registry(service, revocations, log)
        defer { registry.deleteStorageForTesting() }
        pin(registry, id, keyA, "Pixel")

        XCTAssertEqual(registry.forget(deviceID: id), .completed)
        XCTAssertEqual(log.ids, [id])
        XCTAssertEqual(log.calls.first?.entriesThen, [id], "the entry is cleared only AFTER the grants are gone")
        XCTAssertTrue(revocations.entries.isEmpty)
    }

    func testCrashAfterTheEntryWasRecordedIsFinishedAtTheNextLaunchGrantsIncluded() {
        let service = newService(), revocations = FailingRevocations(), log = PurgeLog(revocations)
        let id = UUID().uuidString.lowercased()
        let first = registry(service, revocations, nil)
        defer { first.deleteStorageForTesting() }
        pin(first, id, keyA, "Pixel")
        XCTAssertTrue(revocations.begin(id))                                    // the process dies right here: nothing else ran

        let restarted = registry(service, revocations, log)
        XCTAssertNil(restarted.identityKey(for: id))
        XCTAssertTrue(restarted.deviceIDs.isEmpty)
        XCTAssertEqual(log.ids, [id], "the launch finishes the Forget, grants included")
        XCTAssertTrue(revocations.entries.isEmpty)
    }

    func testCrashAfterThePinWasRemovedBeforeTheGrantsWereDoesNotLeaveGrantsToTheNextPairing() {
        let service = newService(), revocations = FailingRevocations(), log = PurgeLog(revocations)
        let id = UUID().uuidString.lowercased()
        let first = registry(service, revocations, nil)                        // this process never reaches the purge (it died)
        defer { first.deleteStorageForTesting() }
        pin(first, id, keyA, "Pixel")
        revocations.failComplete = true                                         // from here the entry can no longer be cleared: the same state a crash leaves
        XCTAssertEqual(first.forget(deviceID: id), .incomplete)
        XCTAssertEqual(revocations.entries, [id], "the entry survives: it is what finishes the job")

        revocations.failComplete = false
        let restarted = registry(service, revocations, log)
        XCTAssertEqual(log.ids, [id], "the grants are removed at the next launch, BEFORE the device can be paired again")
        XCTAssertTrue(revocations.entries.isEmpty)
        XCTAssertEqual(restarted.replacePin(deviceID: id, expected: .absent, identityKey: keyA, name: "Pixel", verifiedPlatform: "android", at: Date()),
                       .created(deviceID: id))
    }

    func testCrashAfterTheGrantsWereRemovedBeforeTheEntryWasClearedRepeatsTheStepSafely() {
        let service = newService(), revocations = FailingRevocations(), log = PurgeLog(revocations)
        let id = UUID().uuidString.lowercased()
        let first = registry(service, revocations, log)
        defer { first.deleteStorageForTesting() }
        pin(first, id, keyA, "Pixel")
        revocations.failComplete = true
        XCTAssertEqual(first.forget(deviceID: id), .incomplete)
        XCTAssertEqual(log.ids, [id], "the grants were already removed when the entry could not be cleared")

        revocations.failComplete = false
        _ = registry(service, revocations, log)
        XCTAssertEqual(log.ids, [id, id], "idempotent: the step runs again and the entry is then cleared")
        XCTAssertTrue(revocations.entries.isEmpty)
    }

    func testAForgetThatCouldNotBeRecordedChangesAndPurgesNothing() {
        let service = newService(), revocations = FailingRevocations(), log = PurgeLog(revocations)
        let id = UUID().uuidString.lowercased()
        let registry = registry(service, revocations, log)
        defer { registry.deleteStorageForTesting() }
        pin(registry, id, keyA, "Pixel")
        revocations.failBegin = true
        XCTAssertEqual(registry.forget(deviceID: id), .notStarted)
        XCTAssertTrue(log.ids.isEmpty, "refused: the device keeps its pin AND its grants")
        XCTAssertEqual(registry.identityKey(for: id), keyA)
    }

    func testAFailedKeychainWriteDoesNotPurgeYetTheNextLaunchFinishesEverything() {
        let service = newService(), revocations = FailingRevocations(), log = PurgeLog(revocations)
        let id = UUID().uuidString.lowercased()
        let first = registry(service, revocations, nil)
        defer { first.deleteStorageForTesting() }
        pin(first, id, keyA, "Pixel")

        let failing = registry(service, revocations, log, persist: { _ in false })
        XCTAssertEqual(failing.forget(deviceID: id), .incomplete)
        XCTAssertTrue(log.ids.isEmpty, "the pin could not be removed: the grants are kept with it, the entry blocks the device")
        XCTAssertEqual(revocations.entries, [id])

        _ = registry(service, revocations, log)                                // a transient failure is not permanent: the next launch completes
        XCTAssertEqual(log.ids, [id])
        XCTAssertTrue(revocations.entries.isEmpty)
    }

    func testAnUnreadableRevocationRecordPurgesNothingAndNothingIsLostOnceItReadsAgain() {
        let service = newService(), revocations = FailingRevocations(), log = PurgeLog(revocations)
        let id = UUID().uuidString.lowercased()
        let first = registry(service, revocations, nil)
        defer { first.deleteStorageForTesting() }
        pin(first, id, keyA, "Pixel")
        XCTAssertTrue(revocations.begin(id))

        revocations.unreadable = true                                           // a transient read failure at launch
        let locked = registry(service, revocations, log)
        XCTAssertEqual(locked.lock, .revocationsUnreadable)
        XCTAssertNil(locked.identityKey(for: id), "fail closed")
        XCTAssertTrue(log.ids.isEmpty, "unknown is not 'forgotten': nothing is deleted on a guess")

        revocations.unreadable = false
        _ = registry(service, revocations, log)
        XCTAssertEqual(log.ids, [id], "when the record reads again the pending Forget is finished")
        XCTAssertTrue(revocations.entries.isEmpty)
    }
}
