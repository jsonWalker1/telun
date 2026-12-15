import Foundation
import Security
import XCTest
@testable import BridgeyMac

/// N4 follow-up (F1, F2, F3, M1). These drive `TrustLifecycle` — the real coordination of Forget, Reset Identity,
/// trust recovery and the warnings — over a REAL `DeviceRegistry` / `MacTrustRegistry` and a fake Keychain
/// boundary. Only the side effects of PairingCoordinator (sessions, BLE, QR, UI refresh) are spies. What stays
/// outside: that PairingCoordinator wires its effects to these closures, and the SwiftUI rendering of a warning.
final class TrustLifecycleTests: XCTestCase {
    private let service = "dev.bridgey.tests.lifecycle"
    private let account = "trusted-devices-v1"
    private let keyA = Data(repeating: 1, count: 65).base64EncodedString()
    private let keyB = Data(repeating: 2, count: 65).base64EncodedString()
    private let keyC = Data(repeating: 3, count: 65).base64EncodedString()
    private let a = UUID().uuidString.lowercased()
    private let b = UUID().uuidString.lowercased()
    private let c = UUID().uuidString.lowercased()

    /// Revocation record whose behaviour a test can change; `entries` is the tombstone list.
    private final class Revocations: RevocationStoring {
        var entries: Set<String> = []
        var failBegin = false
        func read() -> RevocationState { entries.isEmpty ? .empty : .ids(entries) }
        func begin(_ id: String) -> Bool { if failBegin { return false }; entries.insert(id); return true }
        func complete(_ id: String) -> Bool { entries = entries.filter { !MacTrustRegistry.sameDevice($0, id) }; return true }
    }

    /// A revocation record that refuses to begin for chosen devices only (the others work).
    private final class PerDeviceRevocations: RevocationStoring {
        var entries: Set<String> = []
        var failing: Set<String> = []
        func read() -> RevocationState { entries.isEmpty ? .empty : .ids(entries) }
        func begin(_ id: String) -> Bool {
            if failing.contains(where: { MacTrustRegistry.sameDevice($0, id) }) { return false }
            entries.insert(id); return true
        }
        func complete(_ id: String) -> Bool { entries = entries.filter { !MacTrustRegistry.sameDevice($0, id) }; return true }
    }

    private final class FlipRevocations: RevocationStoring {
        var entries: Set<String> = []
        var unreadable = false
        func read() -> RevocationState { unreadable ? .unreadable : (entries.isEmpty ? .empty : .ids(entries)) }
        func begin(_ id: String) -> Bool { if unreadable { return false }; entries.insert(id); return true }
        func complete(_ id: String) -> Bool { if unreadable { return false }; entries = entries.filter { !MacTrustRegistry.sameDevice($0, id) }; return true }
    }

    private final class UnreadableRevocations: RevocationStoring {
        func read() -> RevocationState { .unreadable }
        func begin(_ id: String) -> Bool { false }
        func complete(_ id: String) -> Bool { false }
    }

    private final class Toggle { var persistOK = true }

    private func isResetNotCompleted(_ warning: TrustWarning) -> Bool {
        if case .resetIdentityNotCompleted = warning.kind { return true }
        return false
    }

    private final class Spy {
        var calls: [String] = []
        var rotateResult = true
        var pairAgain: [String] = []
        var refreshes = 0
        func count(_ prefix: String) -> Int { calls.filter { $0.hasPrefix(prefix) }.count }
    }

    private struct Harness {
        let keychain: FakeKeychain
        let revocations: Revocations
        let devices: DeviceRegistry
        let lifecycle: TrustLifecycle
        let spy: Spy
        var store: RevocationStoring?
        var warnings: [TrustWarning] { lifecycle.warnings.items }
    }

    private func blob(_ pins: [(String, String, String)]) throws -> Data {
        try JSONEncoder().encode(Dictionary(uniqueKeysWithValues: pins.map {
            ($0.0, MacTrustedDevice(id: $0.0, name: $0.1, identityKey: $0.2))
        }))
    }

    private func harness(pins: [(String, String, String)], readFailure: OSStatus? = nil, persistFails: Bool = false,
                         revoked: Set<String> = [], store: RevocationStoring? = nil, toggle: Toggle? = nil,
                         keychain existing: FakeKeychain? = nil, afterReset: ((String, FakeKeychain) -> Void)? = nil) throws -> Harness {
        let keychain = existing ?? FakeKeychain()
        if existing == nil, !pins.isEmpty { keychain.seed(try blob(pins), service: service, account: account) }
        keychain.readFailure = readFailure
        let revocations = Revocations()
        revocations.entries = revoked
        let persist: ((Data) -> Bool)? = toggle.map { box in { _ in box.persistOK } } ?? (persistFails ? { _ in false } : nil)
        let trust = MacTrustRegistry(service: service, migrating: [], persist: persist,
                                     revocations: store ?? revocations, keychain: keychain)
        let devices = DeviceRegistry(trust: trust)
        let spy = Spy()
        var effects = TrustLifecycle.Effects()
        effects.qrDeviceForgotten = { spy.calls.append("qrForgotten:\($0)") }
        effects.resetDeviceState = { spy.calls.append("resetState:\($0)"); afterReset?($0, keychain) }
        effects.endSession = { spy.calls.append("endSession:\($0)") }
        effects.invalidateQrOffers = { spy.calls.append("invalidateQr") }
        effects.rotateIdentity = { spy.calls.append("rotate"); return spy.rotateResult }
        effects.identityRotationFailed = { spy.calls.append("rotationFailed") }
        effects.identityRecovered = { spy.calls.append("identityRecovered") }
        effects.devicesToPairAgain = { spy.pairAgain = $0 }
        effects.trustedSetChanged = { spy.calls.append("trustedSetChanged") }
        effects.runDeferredConsumers = { spy.calls.append("deferredConsumers") }
        effects.bleReconsider = { spy.calls.append("ble") }
        effects.trustReadable = { spy.calls.append("trustReadable") }
        effects.refresh = { spy.refreshes += 1 }
        let lifecycle = TrustLifecycle(registry: devices, productName: "Telun", effects: effects)
        return Harness(keychain: keychain, revocations: revocations, devices: devices, lifecycle: lifecycle, spy: spy,
                       store: store)
    }

    // MARK: - M1: Reset Identity

    func testResetIdentityIsRefusedWhileThePairingListIsUnreadableAndChangesNothing() throws {
        let h = try harness(pins: [(a, "A", keyA)], readFailure: errSecInteractionNotAllowed)
        XCTAssertEqual(h.lifecycle.resetIdentity(), .refused)
        XCTAssertEqual(h.spy.count("invalidateQr"), 0, "no QR offer invalidated")
        XCTAssertEqual(h.spy.count("rotate"), 0, "no identity rotated")
        XCTAssertEqual(h.spy.count("resetState"), 0)
        XCTAssertEqual(h.keychain.writes, 0, "no pairing state touched")
        XCTAssertEqual(h.warnings.map(\.kind), [.resetIdentityRefused])
        XCTAssertEqual(h.warnings.first?.title, "Couldn’t reset identity")
        XCTAssertTrue(h.warnings[0].message.contains("nothing was reset"))
    }

    func testResetIdentityOnASuccessfullyEmptyRegistryCompletes() throws {
        let h = try harness(pins: [])
        XCTAssertEqual(h.lifecycle.resetIdentity(), .completed)
        XCTAssertEqual(h.spy.count("rotate"), 1)
        XCTAssertEqual(h.spy.count("identityRecovered"), 1)
        XCTAssertTrue(h.warnings.isEmpty)
        XCTAssertEqual(h.spy.pairAgain, [])
    }

    func testResetIdentityRemovesEveryPairingAndOnlyThenRotatesTheKey() throws {
        let h = try harness(pins: [(a, "A", keyA), (b, "B", keyB)])
        XCTAssertEqual(h.lifecycle.resetIdentity(), .completed)
        XCTAssertTrue(h.devices.trustedDeviceIDs.isEmpty)
        XCTAssertEqual(h.spy.pairAgain, ["A", "B"])
        let order = h.spy.calls.filter { $0 == "invalidateQr" || $0 == "rotate" || $0.hasPrefix("resetState") }
        XCTAssertEqual(order.first, "invalidateQr")
        XCTAssertEqual(order.last, "rotate", "the key is rotated after every pairing was removed")
        XCTAssertTrue(h.warnings.isEmpty)
    }

    func testResetIdentityIsAllowedAgainAfterRecovery() throws {
        let h = try harness(pins: [(a, "A", keyA)], readFailure: errSecInteractionNotAllowed)
        XCTAssertEqual(h.lifecycle.resetIdentity(), .refused)
        h.keychain.readFailure = nil
        XCTAssertEqual(h.lifecycle.recoverTrustIfLocked(), .recovered)
        XCTAssertTrue(h.warnings.isEmpty, "the refusal no longer applies once the list is readable")
        XCTAssertEqual(h.lifecycle.resetIdentity(), .completed)
    }

    // MARK: - F2: a successful reset never clears an unresolved Forget warning

    func testResetIdentityDoesNotRotateWhileARemovalIsOnlyBlockedAndKeepsEveryWarning() throws {
        let h = try harness(pins: [(a, "A", keyA), (b, "B", keyB)], persistFails: true)
        XCTAssertEqual(h.lifecycle.forget(a), .incomplete) // the blob write fails: blocked, not finished
        guard case .notCompleted = h.lifecycle.resetIdentity() else { return XCTFail("A-1: an unfinished removal must stop the reset") }
        XCTAssertEqual(h.spy.count("rotate"), 0, "never rotate on the strength of a ledger entry alone")
        XCTAssertTrue(h.warnings.contains { $0.kind == .forgetIncomplete(deviceID: a) }, "F2: not wiped")
        XCTAssertTrue(h.warnings.contains { $0.kind == .forgetIncomplete(deviceID: b) })
        XCTAssertTrue(h.warnings.contains(where: isResetNotCompleted))
        XCTAssertEqual(h.spy.pairAgain, [], "no device was verified as removed")
    }

    // MARK: - Integration with QR pairing: the QR offer ends only when the Forget took effect (same as the phone)

    func testAForgetThatDidNotStartLeavesTheQrOfferAndTheSessionAlone() throws {
        let h = try harness(pins: [(a, "A", keyA)])
        h.revocations.failBegin = true
        XCTAssertEqual(h.lifecycle.forget(a), .notStarted)
        XCTAssertEqual(h.spy.count("qrForgotten"), 0, "nothing changed, so the QR offer is not cancelled")
        XCTAssertEqual(h.spy.count("endSession"), 0)
        XCTAssertEqual(h.devices.trustedDeviceIDs, [a])
    }

    func testAForgetThatTookEffectEndsTheQrOffer() throws {
        let done = try harness(pins: [(a, "A", keyA)])
        XCTAssertEqual(done.lifecycle.forget(a), .completed)
        XCTAssertEqual(done.spy.count("qrForgotten:\(a)"), 1)
        let blocked = try harness(pins: [(a, "A", keyA)], persistFails: true)
        XCTAssertEqual(blocked.lifecycle.forget(a), .incomplete)
        XCTAssertEqual(blocked.spy.count("qrForgotten:\(a)"), 1, "an incomplete Forget also ends the offer: the device is untrusted")
    }

    func testResetIdentityStopsBeforeRotatingTheKeyWhenAForgetDidNotStart() throws {
        let h = try harness(pins: [(a, "A", keyA), (b, "B", keyB)])
        h.revocations.failBegin = true
        guard case let .notCompleted(notRemoved) = h.lifecycle.resetIdentity() else { return XCTFail("must stop") }
        XCTAssertEqual(notRemoved, ["A", "B"])
        XCTAssertEqual(h.spy.count("rotate"), 0, "the identity was not rotated")
        XCTAssertEqual(h.spy.pairAgain, [], "devices that are still paired are not listed as removed")
        XCTAssertEqual(h.devices.trustedDeviceIDs, [a, b])
        XCTAssertEqual(Set(h.warnings.map(\.id)), ["forget:\(a)", "forget:\(b)", "reset-identity"])
        XCTAssertTrue(h.warnings.first { $0.id == "reset-identity" }!.message.contains("No device was verified as removed"))
        XCTAssertEqual(h.spy.count("endSession"), 0, "a Forget that did not start ends no session")
        // The user retries once it works: devices are removed, the key rotated, the stop warning is gone.
        h.revocations.failBegin = false
        XCTAssertEqual(h.lifecycle.resetIdentity(), .completed)
        XCTAssertTrue(h.warnings.isEmpty)
        XCTAssertEqual(h.spy.count("rotate"), 1)
    }

    func testResetIdentityReportsOnlyTheDevicesThatReallyWereRemovedAsPairAgain() throws {
        let h = try harness(pins: [(a, "A", keyA), (b, "B", keyB)])
        // `a` cannot even be recorded; `b` can.
        final class PerDevice: RevocationStoring {
            var entries: Set<String> = []
            let failing: String
            init(failing: String) { self.failing = failing }
            func read() -> RevocationState { entries.isEmpty ? .empty : .ids(entries) }
            func begin(_ id: String) -> Bool { if MacTrustRegistry.sameDevice(id, failing) { return false }; entries.insert(id); return true }
            func complete(_ id: String) -> Bool { entries.remove(id); return true }
        }
        let keychain = h.keychain
        let trust = MacTrustRegistry(service: service, migrating: [], revocations: PerDevice(failing: a), keychain: keychain)
        let spy = Spy()
        var effects = TrustLifecycle.Effects()
        effects.devicesToPairAgain = { spy.pairAgain = $0 }
        effects.rotateIdentity = { spy.calls.append("rotate"); return true }
        let lifecycle = TrustLifecycle(registry: DeviceRegistry(trust: trust), productName: "Telun", effects: effects)
        guard case let .notCompleted(notRemoved) = lifecycle.resetIdentity() else { return XCTFail() }
        XCTAssertEqual(notRemoved, ["A"])
        XCTAssertEqual(spy.pairAgain, ["B"], "no false confirmation that A was removed")
        XCTAssertEqual(spy.count("rotate"), 0)
    }

    // MARK: - F1/F3: Forget warnings are visible, bound to their device and resolved precisely

    func testAForgetThatDidNotStartRaisesAWarningWhileTheSessionAndTheDeviceStayIntact() throws {
        let h = try harness(pins: [(a, "A", keyA)])
        h.revocations.failBegin = true
        XCTAssertEqual(h.lifecycle.forget(a), .notStarted)
        XCTAssertEqual(h.spy.count("endSession"), 0, "the active connection is kept")
        XCTAssertEqual(h.spy.count("resetState"), 0)
        XCTAssertEqual(h.devices.trustedDeviceIDs, [a], "still paired and trusted")
        let warning = try XCTUnwrap(h.warnings.first)
        XCTAssertEqual(warning.title, "Couldn’t remove device")
        XCTAssertEqual(warning.kind, .forgetNotStarted(deviceID: a))
        XCTAssertTrue(warning.message.contains("was not removed"), warning.message)
        XCTAssertTrue(warning.message.contains("still paired"), warning.message)
        XCTAssertFalse(warning.message.lowercased().contains("blocked"), warning.message)
    }

    func testAnIncompleteForgetIsClearlyDifferentFromANotStartedOne() throws {
        let h = try harness(pins: [(a, "A", keyA), (b, "B", keyB)], persistFails: true)
        h.revocations.failBegin = false
        XCTAssertEqual(h.lifecycle.forget(a), .incomplete)
        let incomplete = try XCTUnwrap(h.warnings.first)
        XCTAssertEqual(incomplete.title, "Couldn’t remove device")
        XCTAssertTrue(incomplete.message.contains("is blocked"), incomplete.message)
        XCTAssertTrue(incomplete.message.contains("isn't finished"), incomplete.message)
        XCTAssertFalse(incomplete.message.contains("still paired"), incomplete.message)
        XCTAssertEqual(h.spy.count("endSession:\(a)"), 1, "the blocked device's session is ended")
        XCTAssertNil(h.devices.identityKey(for: a))
    }

    func testASuccessfulForgetAfterAFailedOneResolvesOnlyThatDevicesWarning() throws {
        let h = try harness(pins: [(a, "A", keyA), (b, "B", keyB)])
        h.revocations.failBegin = true
        XCTAssertEqual(h.lifecycle.forget(a), .notStarted)
        XCTAssertEqual(h.lifecycle.forget(b), .notStarted)
        XCTAssertEqual(Set(h.warnings.map(\.id)), ["forget:\(a)", "forget:\(b)"], "several failed Forgets coexist")
        h.revocations.failBegin = false
        XCTAssertEqual(h.lifecycle.forget(a), .completed)
        XCTAssertEqual(h.warnings.map(\.kind), [.forgetNotStarted(deviceID: b)], "b's warning is not touched by a's success")
        XCTAssertEqual(h.lifecycle.forget(b), .completed)
        XCTAssertTrue(h.warnings.isEmpty)
    }

    func testTheSameDeviceFailingTwiceHasOneWarningAndOtherDevicesAreNotReplaced() throws {
        let h = try harness(pins: [(a, "A", keyA), (b, "B", keyB)])
        h.revocations.failBegin = true
        h.lifecycle.forget(a); h.lifecycle.forget(b); h.lifecycle.forget(a)
        XCTAssertEqual(h.warnings.count, 2)
    }

    func testTheUsersDismissRemovesOnlyThatWarning() throws {
        let h = try harness(pins: [(a, "A", keyA), (b, "B", keyB)])
        h.revocations.failBegin = true
        h.lifecycle.forget(a); h.lifecycle.forget(b)
        h.lifecycle.dismissWarning(id: "forget:\(a)")
        XCTAssertEqual(h.warnings.map(\.kind), [.forgetNotStarted(deviceID: b)])
    }

    func testWarningsReachTheCoordinatorThroughTheCallbackAndSurviveUnrelatedActivity() throws {
        let h = try harness(pins: [(a, "A", keyA), (b, "B", keyB)])
        var published: [[TrustWarning]] = []
        h.lifecycle.onWarningsChanged = { published.append($0) }
        h.revocations.failBegin = true
        h.lifecycle.forget(a)
        XCTAssertEqual(published.last?.map(\.id), ["forget:\(a)"])
        // Another device connecting, a reconnect pass or a retry never calls into the warnings: the only things
        // that change them are the Forget/Reset/Recovery/Dismiss operations of this type.
        h.lifecycle.recoverTrustIfLocked() // not locked: nothing happens
        XCTAssertEqual(published.count, 1)
        XCTAssertEqual(h.lifecycle.warnings.items.count, 1)
    }

    // MARK: - Recovery

    func testAnIncompleteForgetIsResolvedWhenARecoveryFinishesTheRemoval() throws {
        // The trust blob is unreadable at launch while a tombstone for `a` is pending.
        let h = try harness(pins: [(a, "A", keyA), (b, "B", keyB)], readFailure: errSecInteractionNotAllowed, revoked: [a])
        XCTAssertNotNil(h.devices.trustLock)
        XCTAssertEqual(h.lifecycle.forget(a), .incomplete, "recorded, but the blob cannot be rewritten while unreadable")
        XCTAssertEqual(h.warnings.map(\.kind), [.forgetIncomplete(deviceID: a)])
        XCTAssertEqual(h.keychain.writes, 0)

        h.keychain.readFailure = nil
        XCTAssertEqual(h.lifecycle.recoverTrustIfLocked(), .recovered)
        XCTAssertTrue(h.warnings.isEmpty, "the removal finished: the warning's cause is gone")
        XCTAssertNil(h.devices.identityKey(for: a))
        XCTAssertEqual(h.devices.identityKey(for: b), keyB, "the unrelated pin survived")
        XCTAssertTrue(h.revocations.entries.isEmpty)
    }

    func testANotStartedWarningSurvivesARecoveryBecauseTheDeviceIsStillPaired() throws {
        let h = try harness(pins: [(a, "A", keyA)])
        h.revocations.failBegin = true
        h.lifecycle.forget(a)
        h.lifecycle.recoverTrustIfLocked() // not locked
        XCTAssertEqual(h.warnings.map(\.kind), [.forgetNotStarted(deviceID: a)])
    }

    func testRepeatedRetriesWhileTheKeychainStaysLockedNeitherNotifyNorTouchWarnings() throws {
        let h = try harness(pins: [(a, "A", keyA)], readFailure: errSecInteractionNotAllowed)
        _ = h.lifecycle.resetIdentity() // raises the refusal warning
        let before = h.warnings
        for _ in 0..<4 { XCTAssertEqual(h.lifecycle.recoverTrustIfLocked(), .stillLocked) }
        XCTAssertEqual(h.warnings, before)
        for name in ["deferredConsumers", "ble", "trustReadable", "trustedSetChanged"] {
            XCTAssertEqual(h.spy.count(name), 0, "\(name) must not run while still locked")
        }
    }

    func testRecoveryRunsTheConsumersAndBleOnceAfterThePinsAreLoaded() throws {
        let h = try harness(pins: [(a, "A", keyA)], readFailure: errSecInteractionNotAllowed)
        h.keychain.readFailure = nil
        XCTAssertEqual(h.lifecycle.recoverTrustIfLocked(), .recovered)
        XCTAssertEqual(h.devices.trustedDeviceIDs, [a])
        let expected = ["trustedSetChanged", "deferredConsumers", "ble", "trustReadable"]
        XCTAssertEqual(h.spy.calls.filter { expected.contains($0) }, expected, "in this order, once each")
        XCTAssertEqual(h.lifecycle.recoverTrustIfLocked(), .notLocked)
        XCTAssertEqual(h.spy.count("ble"), 1, "BLE reconnect is not repeated")
    }

    // MARK: - F-B1: what Reset Identity reports is what happened, and the list accumulates

    func testAResetThatRemovesSomeAndCannotRemoveOneSaysExactlyThat() throws {
        let store = PerDeviceRevocations()
        store.failing = [b]
        let h = try harness(pins: [(a, "A", keyA), (b, "B", keyB), (c, "C", keyC)], store: store)
        guard case let .notCompleted(notRemoved) = h.lifecycle.resetIdentity() else { return XCTFail("must stop") }
        XCTAssertEqual(notRemoved, ["B"])
        XCTAssertEqual(h.spy.count("rotate"), 0, "the identity is not rotated while any pairing remains")
        XCTAssertEqual(h.devices.trustedDeviceIDs, [b], "only B is still paired")
        XCTAssertEqual(h.spy.pairAgain, ["A", "C"])
        let message = try XCTUnwrap(h.warnings.first(where: isResetNotCompleted)?.message)
        XCTAssertFalse(message.contains("Nothing else was changed"), message)
        XCTAssertTrue(message.contains("2 other devices were removed and must be paired again"), message)
        XCTAssertTrue(message.contains("“B” is not fully removed"), message)
        XCTAssertTrue(message.contains("identity was not reset"), message)
    }

    func testThePairAgainListAccumulatesAcrossAttemptsAndDismissStartsAFreshOne() throws {
        let store = PerDeviceRevocations()
        store.failing = [b]
        let h = try harness(pins: [(a, "A", keyA), (b, "B", keyB), (c, "C", keyC)], store: store)
        _ = h.lifecycle.resetIdentity()
        XCTAssertEqual(h.spy.pairAgain, ["A", "C"])
        store.failing = []
        XCTAssertEqual(h.lifecycle.resetIdentity(), .completed)
        XCTAssertEqual(h.spy.pairAgain, ["A", "B", "C"], "the second attempt does not overwrite the first")
        XCTAssertEqual(h.spy.count("rotate"), 1)
        XCTAssertTrue(h.warnings.isEmpty)
        h.lifecycle.clearPairAgain() // the user dismissed the list
        XCTAssertEqual(h.lifecycle.resetIdentity(), .completed)
        XCTAssertEqual(h.spy.pairAgain, [], "a fresh list")
    }

    func testAResetStoppedWarningResolvesWhenTheBlockingDeviceIsLaterRemoved() throws {
        let store = PerDeviceRevocations()
        store.failing = [b]
        let h = try harness(pins: [(a, "A", keyA), (b, "B", keyB)], store: store)
        _ = h.lifecycle.resetIdentity()
        XCTAssertEqual(Set(h.warnings.map(\.id)), ["forget:\(b)", "reset-identity"])
        store.failing = []
        XCTAssertEqual(h.lifecycle.forget(b), .completed)
        XCTAssertTrue(h.warnings.isEmpty, "both warnings belonged to B and its removal resolves them")
    }

    func testDismissingTheResetWarningLeavesTheForgetWarningsAndTheOtherWayRound() throws {
        let store = PerDeviceRevocations()
        store.failing = [b]
        let h = try harness(pins: [(a, "A", keyA), (b, "B", keyB)], store: store)
        _ = h.lifecycle.resetIdentity()
        h.lifecycle.dismissWarning(id: "reset-identity")
        XCTAssertEqual(h.warnings.map(\.id), ["forget:\(b)"])
        _ = h.lifecycle.resetIdentity()
        h.lifecycle.dismissWarning(id: "forget:\(b)")
        XCTAssertEqual(h.warnings.map(\.id), ["reset-identity"])
    }

    func testTheLogDescriptionNeverContainsADeviceName() throws {
        let store = PerDeviceRevocations()
        store.failing = [b]
        let h = try harness(pins: [(a, "SecretName", keyA), (b, "Private Phone", keyB)], store: store)
        let description = h.lifecycle.resetIdentity().logDescription
        XCTAssertEqual(description, "notCompleted(notRemoved=1)")
        XCTAssertFalse(description.contains("Private"))
    }

    // MARK: - F-B4: an unfinished Forget survives a restart, derived from the revocation ledger

    func testAnUnfinishedForgetIsShownAgainAfterARestartAndIsNotInventedOtherwise() throws {
        let toggle = Toggle()
        toggle.persistOK = false // the blob cannot be rewritten at launch: the removal of `a` stays pending
        let h = try harness(pins: [(a, "A", keyA), (b, "B", keyB)], revoked: [a], toggle: toggle)
        XCTAssertNil(h.devices.identityKey(for: a), "blocked from the start")
        XCTAssertTrue(h.warnings.isEmpty, "nothing is raised before the coordinator asks")
        h.lifecycle.deriveWarningsFromLedger()
        let warning = try XCTUnwrap(h.warnings.first)
        XCTAssertEqual(warning.kind, .forgetIncomplete(deviceID: a))
        XCTAssertFalse(warning.message.contains("“"), "the ledger holds ids only: no invented name")
        XCTAssertTrue(warning.message.contains("is blocked"), warning.message)
        // The removal finishes later: the same warning is resolved.
        toggle.persistOK = true
        XCTAssertEqual(h.lifecycle.forget(a), .completed)
        XCTAssertTrue(h.warnings.isEmpty)
    }

    func testNothingIsDerivedWhenTheLedgerIsEmptyFinishedOrUnreadable() throws {
        let empty = try harness(pins: [(a, "A", keyA)])
        empty.lifecycle.deriveWarningsFromLedger()
        XCTAssertTrue(empty.warnings.isEmpty, "empty ledger: no false warning")

        // A launch whose removal succeeds leaves no pending entry, so nothing is shown.
        let finished = try harness(pins: [(a, "A", keyA), (b, "B", keyB)], revoked: [a])
        finished.lifecycle.deriveWarningsFromLedger()
        XCTAssertTrue(finished.warnings.isEmpty)
        XCTAssertNil(finished.devices.identityKey(for: a))
        XCTAssertEqual(finished.devices.identityKey(for: b), keyB)

        // An unreadable ledger locks the registry: nothing is known, nothing is claimed.
        let unreadable = try harness(pins: [(a, "A", keyA)], store: UnreadableRevocations())
        XCTAssertNotNil(unreadable.devices.trustLock)
        unreadable.lifecycle.deriveWarningsFromLedger()
        XCTAssertTrue(unreadable.warnings.isEmpty)
    }

    func testANotStartedForgetIsNotReconstructedAfterARestart() throws {
        let h = try harness(pins: [(a, "A", keyA)])
        h.revocations.failBegin = true
        h.lifecycle.forget(a)
        XCTAssertEqual(h.warnings.count, 1)
        // A new coordinator instance over the same stores sees a healthy, fully paired device and no ledger entry.
        let restarted = TrustLifecycle(registry: h.devices, productName: "Telun", effects: TrustLifecycle.Effects())
        restarted.deriveWarningsFromLedger()
        XCTAssertTrue(restarted.warnings.items.isEmpty, "there is no reliable source of truth for notStarted")
    }

    // MARK: - Consistency between the warnings and what the UI reads

    func testTheWarningsReachAppStateUnchangedAndTheSummaryTextMatchesTheirNumber() throws {
        let h = try harness(pins: [(a, "A", keyA), (b, "B", keyB)])
        h.revocations.failBegin = true
        h.lifecycle.forget(a); h.lifecycle.forget(b)
        var core = CoreSnapshot()
        core.trustWarnings = h.warnings
        let state = AppStateProjector.project(core)
        XCTAssertEqual(state.trustWarnings, h.warnings, "AppState carries exactly the lifecycle's warnings")
        XCTAssertEqual(state.trustWarnings.map(\.id), h.warnings.map(\.id))
        XCTAssertNil(TrustWarning.compactSummary([]))
        XCTAssertEqual(TrustWarning.compactSummary(Array(h.warnings.prefix(1))), "Couldn’t remove device")
        XCTAssertEqual(TrustWarning.compactSummary(h.warnings), "2 trust problems need attention")
        XCTAssertEqual(AppStateProjector.project(CoreSnapshot()).trustWarnings, [])
    }

    // MARK: - A-1: the key is rotated only after a verified, complete removal

    func testAPendingRevocationFromBeforeBlocksRotationUntilItIsFinishedAndThenARetryRotatesOnce() throws {
        let toggle = Toggle()
        toggle.persistOK = false // the blob cannot be rewritten: the pending removal of `a` cannot finish
        let h = try harness(pins: [(a, "A", keyA), (b, "B", keyB)], revoked: [a], toggle: toggle)
        guard case .notCompleted = h.lifecycle.resetIdentity() else { return XCTFail("pending revocation must stop the reset") }
        XCTAssertEqual(h.spy.count("rotate"), 0)
        // The interrupted reset is repeated once the store works: the pending removal finishes, then it rotates.
        toggle.persistOK = true
        XCTAssertEqual(h.lifecycle.resetIdentity(), .completed)
        XCTAssertEqual(h.spy.count("rotate"), 1)
        XCTAssertTrue(h.revocations.entries.isEmpty)
        XCTAssertTrue(h.devices.trustedDeviceIDs.isEmpty)
        XCTAssertEqual(h.spy.pairAgain, ["B"], "B was the reset's device and its removal finished; A was forgotten by the user earlier")
    }

    func testAnUnreadableLedgerAfterTheForgetsBlocksRotation() throws {
        let store = FlipRevocations()
        let h = try harness(pins: [(a, "A", keyA)], store: store)
        // The ledger becomes unreadable between the gate and the verification.
        var effects = TrustLifecycle.Effects()
        effects.resetDeviceState = { _ in store.unreadable = true } // after the Forget, before the verification
        effects.rotateIdentity = { h.spy.calls.append("rotate"); return true }
        let lifecycle = TrustLifecycle(registry: h.devices, productName: "Telun", effects: effects)
        XCTAssertEqual(lifecycle.resetIdentity(), .notVerified)
        XCTAssertEqual(h.spy.count("rotate"), 0, "nothing can be verified: no rotation")
        XCTAssertEqual(lifecycle.warnings.items.map(\.kind), [.resetIdentityNotVerified])
        XCTAssertNotNil(h.devices.trustLock, "the registry is locked, not empty")
        // Readable again: the same reset completes and the warning goes with the recovery.
        store.unreadable = false
        XCTAssertEqual(lifecycle.recoverTrustIfLocked(), .recovered)
        XCTAssertTrue(lifecycle.warnings.items.isEmpty)
    }

    func testAPinThatSurvivedTheForgetBlocksRotation() throws {
        // After B is forgotten something puts its pin back into the stored blob (an older copy, a failed delete the
        // registry could not see). The verification reads the store again and sees it.
        let h = try harness(pins: [(a, "A", keyA), (b, "B", keyB)], afterReset: { [self] id, keychain in
            if id == [a, b].max() { keychain.seed(try! blob([(b, "B", keyB)]), service: service, account: account) } // after the last Forget
        })
        guard case let .notCompleted(notRemoved) = h.lifecycle.resetIdentity() else { return XCTFail("a surviving pin must stop the reset") }
        XCTAssertEqual(notRemoved, ["B"])
        XCTAssertEqual(h.spy.count("rotate"), 0)
        XCTAssertEqual(h.spy.pairAgain, ["A"], "only the verified removal is listed")
    }

    func testResetIdentityRepeatedAfterACrashBetweenStepsIsSafe() throws {
        // First process: B cannot be recorded, so the reset stops. "Crash": a new registry and lifecycle over the
        // same stores. The second process completes without double work and rotates exactly once.
        let store = PerDeviceRevocations()
        store.failing = [b]
        let first = try harness(pins: [(a, "A", keyA), (b, "B", keyB)], store: store)
        guard case .notCompleted = first.lifecycle.resetIdentity() else { return XCTFail() }
        XCTAssertEqual(first.spy.count("rotate"), 0)
        store.failing = []
        let second = try harness(pins: [], store: store, keychain: first.keychain)
        XCTAssertEqual(second.devices.trustedDeviceIDs, [b], "only B is left after the restart")
        XCTAssertEqual(second.lifecycle.resetIdentity(), .completed)
        XCTAssertEqual(second.spy.count("rotate"), 1)
        XCTAssertEqual(second.lifecycle.resetIdentity(), .completed, "idempotent")
    }

    // MARK: - A-2: a pending removal is shown after a recovery as well

    func testAPendingRemovalThatSurvivesARecoveryIsShownWithoutAFalseWarning() throws {
        let store = FlipRevocations()
        store.entries = [a]
        store.unreadable = true // the launch happened while the revocation record could not be read
        let toggle = Toggle()
        toggle.persistOK = false
        let h = try harness(pins: [(a, "A", keyA), (b, "B", keyB)], store: store, toggle: toggle)
        XCTAssertEqual(h.devices.trustLock, .revocationsUnreadable)
        h.lifecycle.deriveWarningsFromLedger()
        XCTAssertTrue(h.warnings.isEmpty, "nothing is known while locked")

        store.unreadable = false
        XCTAssertEqual(h.lifecycle.recoverTrustIfLocked(), .recovered)
        XCTAssertEqual(h.warnings.map(\.kind), [.forgetIncomplete(deviceID: a)], "only the pending device, none for b")
        // The removal finishes: the warning goes. No destructive action ran on recovery alone.
        XCTAssertEqual(h.keychain.writes, 0)
        toggle.persistOK = true
        XCTAssertEqual(h.lifecycle.forget(a), .completed)
        XCTAssertTrue(h.warnings.isEmpty)
        XCTAssertEqual(h.devices.identityKey(for: b), keyB)
    }

    func testARecoveryDoesNotReplaceANamedWarningWithANamelessOne() throws {
        let toggle = Toggle()
        toggle.persistOK = false
        let h = try harness(pins: [(a, "Pixel", keyA)], toggle: toggle)
        XCTAssertEqual(h.lifecycle.forget(a), .incomplete)
        let named = try XCTUnwrap(h.warnings.first).message
        XCTAssertTrue(named.contains("“Pixel”"))
        h.lifecycle.deriveWarningsFromLedger()
        XCTAssertEqual(h.warnings.first?.message, named, "the derived warning must not overwrite the named one")
    }

    // MARK: - A-3: the text promises nothing that does not happen

    func testTheIncompleteTextNamesTheRealNextStepAndPromisesNoAutomaticRetry() {
        for name in ["Pixel" as String?, nil] {
            let text = ForgetOutcome.incomplete.message(deviceName: name, productName: "Telun")!
            XCTAssertTrue(text.contains("Restart Telun"), text)
            XCTAssertTrue(text.contains("stays blocked"), text)
            XCTAssertFalse(text.contains("readable again"), "no automatic retry on a readable Keychain exists: \(text)")
            XCTAssertFalse(text.lowercased().contains("automatically"), text)
        }
    }

    // MARK: - A-5: the pair-again list

    func testARePairedDeviceLeavesTheListByIdNotByNameAndTheListSurvivesOtherChanges() throws {
        let h = try harness(pins: [(a, "Phone", keyA), (b, "Phone", keyB)]) // two devices with the same name
        XCTAssertEqual(h.lifecycle.resetIdentity(), .completed)
        XCTAssertEqual(h.spy.pairAgain, ["Phone", "Phone"], "equal names are not collapsed")
        h.lifecycle.pairedAgain(deviceID: a.uppercased()) // another spelling of the same id
        XCTAssertEqual(h.spy.pairAgain, ["Phone"], "only that device left the list")
        h.lifecycle.pairedAgain(deviceID: UUID().uuidString.lowercased())
        XCTAssertEqual(h.spy.pairAgain, ["Phone"], "an unknown id changes nothing")
    }

    // MARK: - A-4 / A-6: what the UI projection shows

    func testTheMenuBarSymbolShowsAWarningAndThePairAgainListWaitsForTheIdentity() throws {
        let h = try harness(pins: [(a, "A", keyA)])
        h.revocations.failBegin = true
        h.lifecycle.forget(a)
        var core = CoreSnapshot()
        core.trustWarnings = h.warnings
        core.devicesToPairAgain = ["Pixel"]
        XCTAssertEqual(AppStateProjector.project(core).summary.menuBarSymbol, "exclamationmark.triangle.fill")
        XCTAssertEqual(AppStateProjector.project(CoreSnapshot()).summary.menuBarSymbol, "link.circle")

        // Pair New Phone is disabled while the identity is lost: the card that tells the user to use it is hidden.
        core.identityRecovery = .lost
        XCTAssertEqual(AppStateProjector.project(core).devicesToPairAgain, [])
        core.identityRecovery = nil
        XCTAssertEqual(AppStateProjector.project(core).devicesToPairAgain, ["Pixel"])
        // The warnings are in the state whatever the connection status is.
        core.pairingState = .connected(deviceID: a, peerName: "A")
        XCTAssertEqual(AppStateProjector.project(core).trustWarnings, h.warnings)
    }

    // MARK: - F-2: the verification reconciles warnings whose cause is gone

    func testAnIncompleteWarningIsDroppedWhenTheVerificationFinishesItsRemovalAndOthersAreKept() throws {
        let store = PerDeviceRevocations()
        let toggle = Toggle()
        toggle.persistOK = false
        let h = try harness(pins: [(a, "A", keyA), (b, "B", keyB)], store: store, toggle: toggle)
        XCTAssertEqual(h.lifecycle.forget(a), .incomplete) // the blob cannot be written: a is blocked, not finished
        store.failing = [b]
        XCTAssertEqual(h.lifecycle.forget(b), .notStarted) // b cannot even be recorded: still paired
        XCTAssertEqual(Set(h.warnings.map(\.id)), ["forget:\(a)", "forget:\(b)"])

        toggle.persistOK = true // the store works again: the reset's verification finishes a's removal
        guard case let .notCompleted(notRemoved) = h.lifecycle.resetIdentity() else { return XCTFail("b still blocks the reset") }
        XCTAssertEqual(notRemoved, ["B"])
        XCTAssertEqual(h.spy.count("rotate"), 0)
        XCTAssertNil(h.devices.identityKey(for: a))
        XCTAssertEqual(Set(h.warnings.map(\.id)), ["forget:\(b)", "reset-identity"],
                       "a's finished removal cleared its warning; b's and the reset's remain")
        XCTAssertEqual(h.warnings.first { $0.id == "forget:\(b)" }?.kind, .forgetNotStarted(deviceID: b))
    }

    func testAnUnfinishedRemovalKeepsItsWarningThroughTheVerification() throws {
        let h = try harness(pins: [(a, "A", keyA), (b, "B", keyB)], persistFails: true)
        XCTAssertEqual(h.lifecycle.forget(a), .incomplete)
        guard case .notCompleted = h.lifecycle.resetIdentity() else { return XCTFail() }
        XCTAssertTrue(h.warnings.contains { $0.kind == .forgetIncomplete(deviceID: a) }, "still pending: the warning stays")
        XCTAssertTrue(h.warnings.contains { $0.kind == .forgetIncomplete(deviceID: b) })
    }

    func testTheNotVerifiedWarningSurvivesAnUnrelatedForgetWhileTheLedgerIsUnreadableAndGoesWhenItIsReadable() throws {
        // The real L5 state: the registry is UNLOCKED, load() succeeded, and the ledger becomes unreadable only
        // afterwards (during the verification). The reset ends as notVerified; the registry is not locked.
        let store = FlipRevocations()
        let h = try harness(pins: [(a, "A", keyA)], store: store)
        var calls = 0
        var effects = TrustLifecycle.Effects()
        // trustedSetChanged runs once after the Forget of `a` and once right after the verification's reload:
        // the second call is the moment after load() read the ledger successfully.
        effects.trustedSetChanged = { calls += 1; if calls == 2 { store.unreadable = true } }
        effects.rotateIdentity = { h.spy.calls.append("rotate"); return true }
        let lifecycle = TrustLifecycle(registry: h.devices, productName: "Telun", effects: effects)

        XCTAssertEqual(lifecycle.resetIdentity(), .notVerified)
        XCTAssertNil(h.devices.trustLock, "the registry itself is unlocked: load() succeeded")
        XCTAssertEqual(h.devices.revocationState(), .unreadable, "…but the ledger cannot be read now")
        XCTAssertEqual(h.spy.count("rotate"), 0)
        XCTAssertEqual(lifecycle.warnings.items.map(\.kind), [.resetIdentityNotVerified])

        // The user forgets ANOTHER device (unknown to the registry here): its Forget cannot be recorded either.
        let other = UUID().uuidString.lowercased()
        XCTAssertEqual(lifecycle.forget(other), .notStarted)
        XCTAssertTrue(lifecycle.warnings.items.contains { $0.kind == .resetIdentityNotVerified },
                      "L5: the cause (unreadable ledger) persists, so an unrelated Forget must not clear the warning")
        XCTAssertTrue(lifecycle.warnings.items.contains { $0.kind == .forgetNotStarted(deviceID: other) })

        // The ledger is readable again and a Forget completes: only now is the cause resolved.
        store.unreadable = false
        XCTAssertEqual(lifecycle.forget(other), .completed)
        XCTAssertFalse(lifecycle.warnings.items.contains { $0.kind == .resetIdentityNotVerified }, "resolved by a successful read")
        XCTAssertTrue(lifecycle.warnings.items.isEmpty)
    }

    func testAnUnreadableLedgerAlsoKeepsAForgetIncompleteWarningAndTheOthersDuringAnUnrelatedForget() throws {
        let store = FlipRevocations()
        let toggle = Toggle()
        toggle.persistOK = false
        let h = try harness(pins: [(a, "A", keyA)], store: store, toggle: toggle)
        XCTAssertEqual(h.lifecycle.forget(a), .incomplete)
        store.unreadable = true // the ledger turns unreadable after load(); the registry stays unlocked
        _ = h.lifecycle.forget(UUID().uuidString.lowercased())
        XCTAssertTrue(h.warnings.contains { $0.kind == .forgetIncomplete(deviceID: a) }, "nothing can be concluded: kept")
    }
}
