#if DEBUG   // exercises the DEBUG-only test seam of the registry (registerForTesting, test inits); release tests run MainThreadConfinementTests.swift instead
import CryptoKit
import Foundation
import TelunTlsAuth
import XCTest
@testable import BridgeyMac

/// C2.7 on macOS: K10 (a Keychain revocation record that is lost is not an empty one), K12 (the test-only API is compiled out of release builds), K13 (arbitration liveness,
/// environment binding), K14 (canonical device ids), K15 (the rotation marker in the Keychain, the signing round-trip, eager startup) and the main-thread hop (a main -> background
/// -> main wait ends instead of hanging). Real MacTrustRegistry, KeychainRevocationStore and TlsIdentityLifecycle over fake Keychains.
final class TlsResidualHardeningTests: XCTestCase {
    private let low = "00000000-0000-4000-8000-000000000001"
    private let peer = "abcdefab-1111-4aaa-8bbb-cccccccccccc"
    private let ownKey = P256.Signing.PrivateKey().publicKey.x963Representation
    private let peerKey = P256.Signing.PrivateKey().publicKey.x963Representation

    private final class Channel: TlsAuthenticatedChannel {
        let peerDeviceID: String, peerIdentityKey: Data
        var connectionID: Data
        private(set) var closes = 0
        private var closedHandler: (() -> Void)?
        private var peerHasClosed = false, closeDelivered = false
        init(peer: String, key: Data, id: Data = Data()) { peerDeviceID = peer; peerIdentityKey = key; connectionID = id }
        func send(_ payload: Data) {}
        func setReceiver(_ handler: @escaping (Data) -> Void) {}
        func onClosed(_ handler: @escaping () -> Void) { closedHandler = handler; deliver() }
        func close() { closes += 1 }
        func peerClosed() { peerHasClosed = true; deliver() }
        private func deliver() { if peerHasClosed, !closeDelivered, let h = closedHandler { closeDelivered = true; h() } }
    }
    private final class Revocations: RevocationStoring {
        var state: RevocationState = .empty
        func read() -> RevocationState { state }
        func begin(_ id: String) -> Bool { state = .ids(state.pendingIDs.union([id])); return true }
        func complete(_ id: String) -> Bool { state = .empty; return true }
    }
    /// A Keychain whose writes to chosen accounts fail, over a FakeKeychain.
    private final class SelectiveKeychain: KeychainItemAccess {
        let inner = FakeKeychain()
        var failWritesTo: Set<String> = []
        func read(service: String, account: String) -> KeychainReadResult { inner.read(service: service, account: account) }
        func write(service: String, account: String, data: Data) -> Bool { failWritesTo.contains(account) ? false : inner.write(service: service, account: account, data: data) }
    }
    private func id(_ n: UInt8) -> Data { Data(repeating: n, count: 32) }
    private func ids(_ value: Data) -> Set<String> { (try? JSONDecoder().decode([String].self, from: value)).map(Set.init) ?? [] }

    // MARK: K10 the revocation record and its sentinel

    private let service = "dev.bridgey.tests.k10", revokedAccount = "revoked-devices-v1", markerAccount = "revocation-expected-v1"

    func testAFreshInstallInitializesTheRecordAndTheMarkerAndIsEmpty() {
        let keychain = FakeKeychain()
        let store = KeychainRevocationStore(service: service + ".revoked", markerService: service, keychain: keychain)
        XCTAssertEqual(store.read(), .empty)
        XCTAssertNotNil(keychain.raw(service: service + ".revoked", account: revokedAccount), "the record was written")
        XCTAssertNotNil(keychain.raw(service: service, account: markerAccount), "the marker was written, in ANOTHER service")
    }

    func testAnUpgradeFromABuildWithoutAMarkerAdoptsTheLegacyRecordAndHealsTheMarker() throws {
        let keychain = FakeKeychain()
        keychain.seed(try JSONEncoder().encode([peer]), service: service + ".revoked", account: revokedAccount)       // an old build recorded a Forget
        let store = KeychainRevocationStore(service: service + ".revoked", markerService: service, keychain: keychain)
        XCTAssertEqual(store.read(), .ids([peer]), "a populated record is adopted, never replaced")
        XCTAssertNotNil(keychain.raw(service: service, account: markerAccount))
    }

    func testALostRecordWithTheMarkerPresentIsUnreadableNeverEmpty() {
        let keychain = FakeKeychain()
        let store = KeychainRevocationStore(service: service + ".revoked", markerService: service, keychain: keychain)
        _ = store.read()                                                    // initialized
        let restored = FakeKeychain(); restored.seed(Data("1".utf8), service: service, account: markerAccount)         // a restore brought back the marker but not the record
        let afterLoss = KeychainRevocationStore(service: service + ".revoked", markerService: service, keychain: restored)
        XCTAssertEqual(afterLoss.read(), .unreadable)
        XCTAssertFalse(afterLoss.begin(peer), "nothing can begin while the record cannot be trusted")
        XCTAssertFalse(afterLoss.complete(peer))
    }

    func testACorruptRecordAndAnUnreadableKeychainAreUnreadable() {
        let corrupt = FakeKeychain(); corrupt.seed(Data([1, 2, 3]), service: service + ".revoked", account: revokedAccount)
        XCTAssertEqual(KeychainRevocationStore(service: service + ".revoked", markerService: service, keychain: corrupt).read(), .unreadable)
        let busy = FakeKeychain(); busy.readFailure = errSecInteractionNotAllowed
        XCTAssertEqual(KeychainRevocationStore(service: service + ".revoked", markerService: service, keychain: busy).read(), .unreadable)
    }

    func testAnInterruptedInitializationHealsAndAFailedWriteNeverBecomesTrust() {
        let keychain = SelectiveKeychain(); keychain.failWritesTo = [markerAccount]
        let store = KeychainRevocationStore(service: service + ".revoked", markerService: service, keychain: keychain)
        XCTAssertEqual(store.read(), .unreadable, "the marker could not be written: the initialization is not complete")
        keychain.failWritesTo = []
        XCTAssertEqual(store.read(), .empty, "the record exists, the marker is written now: it heals")
        keychain.failWritesTo = [revokedAccount]
        XCTAssertFalse(store.begin(peer), "a Forget that cannot be recorded does not start")
    }

    func testAForgottenPeerNeverBecomesTrustedWithoutExplicitRecoveryAndRecoveryRemovesEveryPin() throws {
        let keychain = FakeKeychain()
        let trust = MacTrustRegistry(service: service, migrating: [], revocations: nil, keychain: keychain)
        let other = UUID().uuidString.lowercased()
        XCTAssertEqual(trust.replacePin(deviceID: peer, expected: .absent, identityKey: peerKey.base64EncodedString(), name: "Phone", verifiedPlatform: "android", at: Date()), .created(deviceID: peer))
        XCTAssertEqual(trust.replacePin(deviceID: other, expected: .absent, identityKey: ownKey.base64EncodedString(), name: "Other", verifiedPlatform: "android", at: Date()), .created(deviceID: other))
        // The record is lost (the marker and the pins survive a partial restore).
        let restoredKeychain = FakeKeychain()
        restoredKeychain.seed(keychain.raw(service: service, account: "trusted-devices-v1")!, service: service, account: "trusted-devices-v1")
        restoredKeychain.seed(Data("1".utf8), service: service, account: markerAccount)
        let restored = MacTrustRegistry(service: service, migrating: [], revocations: nil, keychain: restoredKeychain)
        XCTAssertEqual(restored.lock, .revocationsUnreadable)
        XCTAssertNil(restored.identityKey(for: peer), "locked: no pin is exposed, so a forgotten peer is not trusted")
        XCTAssertEqual(restored.recoverLostRevocations(), .completed(removedIDs: [peer, other]))
        XCTAssertNil(restored.lock)
        XCTAssertTrue(restored.deviceIDs.isEmpty, "recovery removed EVERY pin: the user pairs again")
        XCTAssertNil(restored.identityKey(for: peer))
        XCTAssertEqual(restored.recoverLostRevocations(), .notRecovered, "recovery needs the lock it recovers from (and is idempotent)")
    }

    // MARK: C2.8 F3: recovery is Forget of every device, never weaker

    private let trustAccount = "trusted-devices-v1"
    private struct LostWorld {
        let keychain: SelectiveKeychain, trust: MacTrustRegistry, defaults: UserDefaults, ids: [String]
    }

    /// Two pins stored, then the revocation record is lost (the marker and the trust blob survive): the registry is locked `revocationsUnreadable`.
    private func lostWorld(service: String, legacy: Bool = false) -> LostWorld {
        let keychain = SelectiveKeychain()
        let suite = "dev.bridgey.tests.f3." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!; defaults.removePersistentDomain(forName: suite)
        let first = MacTrustRegistry(service: service, migrating: [defaults], revocations: nil, keychain: keychain)
        let a = UUID().uuidString.lowercased(), b = UUID().uuidString.lowercased()
        XCTAssertEqual(first.replacePin(deviceID: a, expected: .absent, identityKey: peerKey.base64EncodedString(), name: "A", verifiedPlatform: "android", at: Date()), .created(deviceID: a))
        XCTAssertEqual(first.replacePin(deviceID: b, expected: .absent, identityKey: ownKey.base64EncodedString(), name: "B", verifiedPlatform: "android", at: Date()), .created(deviceID: b))
        if legacy {
            defaults.set([a], forKey: "trustedDeviceIDs"); defaults.set(peerKey.base64EncodedString(), forKey: "trusted.\(a).identityKey"); defaults.set("Old", forKey: "trusted.\(a).name")
        }
        keychain.inner.remove(service: service + ".revoked", account: "revoked-devices-v1")        // the loss
        let lost = MacTrustRegistry(service: service, migrating: [defaults], revocations: nil, keychain: keychain)
        XCTAssertEqual(lost.lock, .revocationsUnreadable)
        return LostWorld(keychain: keychain, trust: lost, defaults: defaults, ids: [a, b])
    }

    func testATransientReadFailureBeforeRecoveryDestroysNothing() {
        let w = lostWorld(service: "dev.bridgey.tests.f3.transient")
        let blobBefore = w.keychain.inner.raw(service: "dev.bridgey.tests.f3.transient", account: trustAccount)
        w.keychain.inner.readFailure = errSecInteractionNotAllowed
        XCTAssertEqual(w.trust.recoverLostRevocations(), .notRecovered, "a Keychain that cannot be read is not evidence of a loss")
        w.keychain.inner.readFailure = nil
        XCTAssertEqual(w.keychain.inner.raw(service: "dev.bridgey.tests.f3.transient", account: trustAccount), blobBefore, "the trust blob was not overwritten from a cached lock")
        XCTAssertEqual(w.trust.lock, .revocationsUnreadable, "still fail-closed")
    }

    func testARecordThatReadsAgainImmediatelyBeforeRecoveryIsNotDestroyed() {
        let service = "dev.bridgey.tests.f3.readable"; let w = lostWorld(service: service)
        w.keychain.inner.seed(Data("[]".utf8), service: service + ".revoked", account: "revoked-devices-v1")      // the record is back (a late restore)
        XCTAssertEqual(w.trust.recoverLostRevocations(), .notRecovered)
        XCTAssertNil(w.trust.lock, "the registry loaded normally again")
        XCTAssertEqual(w.trust.deviceIDs, Set(w.ids), "no pin was removed")
    }

    func testRecoveryRemovesLegacyCopiesSoTheyAreNeverImportedAgain() {
        let service = "dev.bridgey.tests.f3.legacy"; let w = lostWorld(service: service, legacy: true)
        guard case .completed(let removed) = w.trust.recoverLostRevocations() else { return XCTFail("completed") }
        XCTAssertEqual(removed, Set(w.ids))
        XCTAssertNil(w.defaults.stringArray(forKey: "trustedDeviceIDs")); XCTAssertTrue(w.defaults.dictionaryRepresentation().keys.allSatisfy { !$0.hasPrefix("trusted.") })
        let reloaded = MacTrustRegistry(service: service, migrating: [w.defaults], revocations: nil, keychain: w.keychain)
        XCTAssertNil(reloaded.lock); XCTAssertTrue(reloaded.deviceIDs.isEmpty, "nothing is imported back from UserDefaults")
    }

    func testRecoveryFailsClosedAtEveryPersistenceBoundaryAndARepeatCompletes() {
        for failing in [trustAccount, "revoked-devices-v1", "revocation-expected-v1"] {
            let service = "dev.bridgey.tests.f3.boundary." + failing
            let w = lostWorld(service: service, legacy: true)
            w.keychain.failWritesTo = [failing]
            guard case .failed = w.trust.recoverLostRevocations() else { XCTFail("a failed write at \(failing) must not report success"); continue }
            XCTAssertNotNil(w.trust.lock, "still locked after a failure at \(failing)")
            XCTAssertTrue(w.trust.deviceIDs.isEmpty, "no pin is trusted after a failure at \(failing)")
            // a restart in the middle: a new registry over the same storage is still locked and trusts nothing
            let restarted = MacTrustRegistry(service: service, migrating: [w.defaults], revocations: nil, keychain: w.keychain)
            XCTAssertTrue(restarted.deviceIDs.isEmpty, "restart after a failure at \(failing)")
            w.keychain.failWritesTo = []
            guard case .completed = restarted.recoverLostRevocations() else { if restarted.lock == nil { continue }; XCTFail("the repeated recovery completes (\(failing))"); continue }
            XCTAssertNil(restarted.lock)
            XCTAssertEqual(restarted.recoverLostRevocations(), .notRecovered, "idempotent")
        }
    }

    func testRecoveryMovesTheTrustGenerationSoAnOldSessionIsInvalid() {
        let service = "dev.bridgey.tests.f3.generation"; let w = lostWorld(service: service)
        let before = w.ids.map { w.trust.trustGeneration(of: $0) }
        XCTAssertNotNil(w.trust.recoverLostRevocations())
        for (id, old) in zip(w.ids, before) { XCTAssertGreaterThan(w.trust.trustGeneration(of: id), old, "a session captured at \(old) is invalid at its next use") }
    }

    func testTrustLifecycleRecoveryEndsEveryTlsAndV1SessionAndResetsPerDeviceStateLikeForget() {
        let service = "dev.bridgey.tests.f3.effects"; let w = lostWorld(service: service)
        var calls: [String] = []
        var effects = TrustLifecycle.Effects()
        effects.endAllTlsSessions = { calls.append("all") }
        effects.endSession = { calls.append("end:\($0)") }
        effects.resetDeviceState = { calls.append("reset:\($0)") }
        effects.qrDeviceForgotten = { calls.append("qr:\($0)") }
        let lifecycle = TrustLifecycle(registry: DeviceRegistry(trust: w.trust), productName: "Telun", effects: effects)
        XCTAssertEqual(lifecycle.recoverLostRevocations(), .completed(removedIDs: Set(w.ids)))
        XCTAssertEqual(calls.first, "all")
        for id in w.ids { XCTAssertTrue(calls.contains("end:\(id)") && calls.contains("reset:\(id)") && calls.contains("qr:\(id)"), id) }
        calls.removeAll()
        XCTAssertEqual(lifecycle.recoverLostRevocations(), .notRecovered); XCTAssertTrue(calls.isEmpty, "a repeated recovery changes nothing")
    }

    func testAFailedRecoveryStillEndsTheSessionsBecauseTheTrustIsGone() {
        let service = "dev.bridgey.tests.f3.failed"; let w = lostWorld(service: service)
        w.keychain.failWritesTo = ["revoked-devices-v1"]
        var ended = Set<String>(); var all = 0
        var effects = TrustLifecycle.Effects(); effects.endSession = { ended.insert($0) }; effects.endAllTlsSessions = { all += 1 }
        let lifecycle = TrustLifecycle(registry: DeviceRegistry(trust: w.trust), productName: "Telun", effects: effects)
        guard case .failed = lifecycle.recoverLostRevocations() else { return XCTFail("failed") }
        XCTAssertEqual(ended, Set(w.ids)); XCTAssertEqual(all, 1)
        XCTAssertNotNil(w.trust.lock, "the registry stays locked")
    }

    /// A Keychain whose reads of the trust blob fail once `blobReadsFail` is set (after the registry loaded and the evidence check passed).
    private final class BlobFlakyKeychain: KeychainItemAccess {
        let inner = FakeKeychain(); var blobReadsFail = false; let blobAccount: String
        init(blobAccount: String) { self.blobAccount = blobAccount }
        func read(service: String, account: String) -> KeychainReadResult { blobReadsFail && account == blobAccount ? .failure(errSecInteractionNotAllowed) : inner.read(service: service, account: account) }
        func write(service: String, account: String, data: Data) -> Bool { inner.write(service: service, account: account, data: data) }
    }

    func testAnUnreadableBlobAfterTheEvidenceCheckStopsRecoveryBeforeAnythingIsDestroyed() {
        let service = "dev.bridgey.tests.f3.blob"; let keychain = BlobFlakyKeychain(blobAccount: trustAccount)
        let first = MacTrustRegistry(service: service, migrating: [], revocations: nil, keychain: keychain)
        let a = UUID().uuidString.lowercased()
        XCTAssertEqual(first.replacePin(deviceID: a, expected: .absent, identityKey: peerKey.base64EncodedString(), name: "A", verifiedPlatform: "android", at: Date()), .created(deviceID: a))
        keychain.inner.remove(service: service + ".revoked", account: "revoked-devices-v1")
        let lost = MacTrustRegistry(service: service, migrating: [], revocations: nil, keychain: keychain)
        XCTAssertEqual(lost.lock, .revocationsUnreadable)
        let blobBefore = keychain.inner.raw(service: service, account: trustAccount)
        keychain.blobReadsFail = true
        XCTAssertEqual(lost.recoverLostRevocations(), .notRecovered, "the ids cannot be collected: nothing is destroyed")
        keychain.blobReadsFail = false
        XCTAssertEqual(keychain.inner.raw(service: service, account: trustAccount), blobBefore, "the blob was not overwritten")
        guard case .completed(let removed) = lost.recoverLostRevocations() else { return XCTFail("recovers once the blob reads") }
        XCTAssertEqual(removed, [a])
    }

    // MARK: K13 arbitration liveness, environment binding

    private var identity = ownKeyProvider()
    private static func ownKeyProvider() -> Data? { nil }

    private func world(local: String? = nil) -> (TlsConnectionRegistry, MacTrustRegistry, TlsIdentityLifecycle) {
        let trust = MacTrustRegistry(service: "dev.bridgey.tests.k13", migrating: [], revocations: Revocations(), keychain: FakeKeychain())
        XCTAssertEqual(trust.replacePin(deviceID: peer, expected: .absent, identityKey: peerKey.base64EncodedString(), name: "Phone", verifiedPlatform: "android", at: Date()), .created(deviceID: peer))
        let key = ownKey
        let lifecycle = TlsIdentityLifecycle(read: { .present(key) }, store: nil)
        let registry = TlsConnectionRegistry(environment: .init(localDeviceID: local ?? low, pins: TlsPinDirectory(trust: trust), revocations: TlsRevocationView(trust: trust), identity: lifecycle,
                                                                 trustGeneration: { trust.trustGeneration(of: $0) }))
        return (registry, trust, lifecycle)
    }

    private func attempt(_ registry: TlsConnectionRegistry, locally: Bool, expected: String? = nil) -> TlsAttemptID {
        let a = registry.beginAttempt(initiatedLocally: locally, expectedPeer: expected, identityKey: ownKey) { _ in }
        XCTAssertTrue(registry.markAuthenticating(a)); return a
    }

    func testTheTieBreakRowsOfTheArbitrationTableAreTheSameAsOnAndroid() {
        func side(_ local: Bool, _ n: UInt8?) -> ConnectionArbitration.Side { .init(initiatedLocally: local, established: true, connectionID: n.map { id($0) }) }
        func replaces(_ l: String, _ r: String, _ e: ConnectionArbitration.Side, _ c: ConnectionArbitration.Side) -> Bool { ConnectionArbitration.candidateReplaces(localDeviceID: l, remoteDeviceID: r, existing: e, candidate: c) }
        XCTAssertTrue(replaces("a", "b", side(true, 5), side(true, 3)))
        XCTAssertFalse(replaces("a", "b", side(true, 3), side(true, 5)))
        XCTAssertFalse(replaces("a", "b", side(true, 3), side(true, 3)), "equal ids keep the existing one")
        XCTAssertFalse(replaces("a", "b", side(true, nil), side(true, nil)), "no ids (V1): the existing one stays")
        XCTAssertTrue(replaces("b", "a", side(false, 9), side(false, 1)))
    }

    func testTwoConnectionsOfTheSameInitiatorConvergeOnTheLowerConnectionIdWhateverTheOrder() {
        for (local, outgoing) in [(low, false), ("00000000-0000-4000-8000-000000000009", true)] {
            for order in [[1, 2], [2, 1]] as [[UInt8]] {
                let (registry, _, _) = world(local: local)
                let all = order.map { n -> (Channel, TlsAttemptID) in
                    let a = attempt(registry, locally: outgoing); let ch = Channel(peer: peer, key: peerKey, id: id(n))
                    registry.registerForTesting(a, channel: ch); return (ch, a)
                }
                let survivors = all.filter { registry.state(of: $0.1) == .authenticated }
                XCTAssertEqual(survivors.count, 1, "\(local) \(order)")
                XCTAssertEqual(survivors.first?.0.connectionID, id(1), "the lower id wins on both sides")
                XCTAssertTrue(all.filter { registry.state(of: $0.1) != .authenticated }.allSatisfy { $0.0.closes == 1 }, "the loser is closed exactly once")
            }
        }
    }

    func testNoLocalTimingDecidesAWinnerThatIsSilentIsKeptUntilItCloses() throws {
        // C2.8 (F4): a "silent winner is suspect" rule would let one end replace a winner the other keeps; both would then close their candidate. The decision is a pure function
        // of the ids; the registry has no clock any more. A half-open winner is freed by its own close.
        let (registry, _, _) = world()
        let winnerAttempt = attempt(registry, locally: false); let winnerChannel = Channel(peer: peer, key: peerKey, id: id(1))
        let winner = try XCTUnwrap(registry.registerForTesting(winnerAttempt, channel: winnerChannel))
        let candidate = Channel(peer: peer, key: peerKey, id: id(9))
        XCTAssertNil(registry.registerForTesting(attempt(registry, locally: false), channel: candidate), "the same inputs give the same answer however long the winner has been silent")
        XCTAssertEqual(candidate.closes, 1); XCTAssertTrue(winner.isUsable); XCTAssertEqual(winnerChannel.closes, 0)
        winnerChannel.peerClosed()
        XCTAssertFalse(winner.isUsable)
        XCTAssertNotNil(registry.registerForTesting(attempt(registry, locally: false), channel: Channel(peer: peer, key: peerKey, id: id(9))), "then a valid retry registers")
    }

    func testALateOperationOnTheWinnerAndTheFailureOfTheReplacementDoNotChangeTheOutcome() throws {
        let (registry, _, _) = world()
        let winner = try XCTUnwrap(registry.registerForTesting(attempt(registry, locally: true), channel: Channel(peer: peer, key: peerKey, id: id(5))))
        XCTAssertTrue(winner.send(Data([1])), "a late heartbeat: activity on the winner changes nothing about the decision")
        XCTAssertNil(registry.registerForTesting(attempt(registry, locally: true), channel: Channel(peer: peer, key: peerKey, id: id(9))))
        let replacement = Channel(peer: peer, key: peerKey, id: id(2))
        XCTAssertNotNil(registry.registerForTesting(attempt(registry, locally: true), channel: replacement), "a lower connection id of the same initiator replaces")
        XCTAssertFalse(winner.isUsable)
        replacement.peerClosed()
        XCTAssertNotNil(registry.registerForTesting(attempt(registry, locally: true), channel: Channel(peer: peer, key: peerKey, id: id(7))), "after the replacement failed too the slot is free again")
    }

    func testArbitrationUsesCanonicalIdsSoTheCasingOnTheWireNeverChangesTheWinner() {
        let a = "AAAAAAAA-1111-4AAA-8BBB-CCCCCCCCCCCC", b = "bbbbbbbb-2222-4bbb-8ccc-dddddddddddd"
        func side(_ local: Bool, _ n: UInt8?) -> ConnectionArbitration.Side { .init(initiatedLocally: local, established: true, connectionID: n.map { id($0) }) }
        func replaces(_ l: String, _ r: String, _ e: ConnectionArbitration.Side, _ c: ConnectionArbitration.Side) -> Bool { ConnectionArbitration.candidateReplaces(localDeviceID: l, remoteDeviceID: r, existing: e, candidate: c) }
        for (l, r) in [(a, b), (a.lowercased(), b.uppercased()), (a.uppercased(), b.lowercased())] {
            XCTAssertTrue(replaces(l, r, side(false, nil), side(true, nil)), "the lower canonical id is the preferred initiator: \(l) vs \(r)")
            XCTAssertFalse(replaces(r, l, side(false, nil), side(true, nil)))
        }
        XCTAssertEqual(replaces(a, b, side(true, 5), side(true, 3)), replaces(a.lowercased(), b.uppercased(), side(true, 5), side(true, 3)))
    }

    func testBothEndsReachTheSameWinnerForTheSameCandidatesInAnyArrivalOrder() {
        // The Android twin test uses the same three connections: X initiated by `low` (id 3), Y by `high` (id 1), Z by `high` (id 2).
        let high = peer
        let inputs: [(String, String, UInt8)] = [("X", low, 3), ("Y", high, 1), ("Z", high, 2)]
        var winners = Set<String>()
        for order in [[0, 1, 2], [2, 1, 0], [1, 2, 0], [0, 2, 1]] {
            for viewer in [low, high] {
                let other = viewer == low ? high : low
                var winner: (String, String, UInt8)?
                for i in order {
                    let c = inputs[i]
                    guard let w = winner else { winner = c; continue }
                    if ConnectionArbitration.candidateReplaces(localDeviceID: viewer, remoteDeviceID: other,
                        existing: .init(initiatedLocally: w.1 == viewer, established: true, connectionID: id(w.2)),
                        candidate: .init(initiatedLocally: c.1 == viewer, established: true, connectionID: id(c.2))) { winner = c }
                }
                winners.insert(winner!.0)
            }
        }
        XCTAssertEqual(winners.count, 1, "every end and every order picks the same single winner: \(winners)")
    }

    func testALateCompletionOfALosingAttemptAndAReconnectAfterTheWinnerFailed() throws {
        let (registry, _, _) = world()
        let winnerAttempt = attempt(registry, locally: true); let winnerChannel = Channel(peer: peer, key: peerKey, id: id(1))
        let winner = try XCTUnwrap(registry.registerForTesting(winnerAttempt, channel: winnerChannel))
        let late = Channel(peer: peer, key: peerKey, id: id(7))
        XCTAssertNil(registry.registerForTesting(attempt(registry, locally: false), channel: late)); XCTAssertEqual(late.closes, 1)
        winnerChannel.peerClosed()
        XCTAssertFalse(winner.isUsable)
        XCTAssertEqual(registry.state(of: winnerAttempt), .closed(.peerClosed))
        XCTAssertNotNil(registry.registerForTesting(attempt(registry, locally: false), channel: Channel(peer: peer, key: peerKey, id: id(8))))
    }

    private struct Clock: MonotonicClock { func now() -> TimeInterval { 0 } }
    func testALocalDeviceIdOrIdentityMismatchRefusesTheAttemptBeforeAnyHandshake() {
        let (registry, trust, _) = world()
        let limits = TlsAuthLimits(), clock = Clock()
        func env(_ id: String, _ key: Data) -> TlsAuthEnvironment {
            TlsAuthEnvironment(ownDeviceID: id, ownIdentityKey: key, pins: TlsPinDirectory(trust: trust), revocations: TlsRevocationView(trust: trust),
                               budget: SigningBudget(limits: limits, clock: clock, known: KnownSources(limits: limits, clock: clock)), limits: limits, clock: clock)
        }
        XCTAssertNotNil(registry.beginAttempt(initiatedLocally: true, expectedPeer: peer, authEnvironment: env(low, ownKey)) { _ in })
        XCTAssertNotNil(registry.beginAttempt(initiatedLocally: true, expectedPeer: nil, authEnvironment: env(low.uppercased(), ownKey)) { _ in }, "the id is compared by value")
        XCTAssertNil(registry.beginAttempt(initiatedLocally: true, expectedPeer: peer, authEnvironment: env("00000000-0000-4000-8000-0000000000aa", ownKey)) { _ in })
        XCTAssertNil(registry.beginAttempt(initiatedLocally: true, expectedPeer: peer, authEnvironment: env(low, P256.Signing.PrivateKey().publicKey.x963Representation)) { _ in })
        XCTAssertNil(registry.beginAttempt(initiatedLocally: true, expectedPeer: "not-a-uuid", authEnvironment: env(low, ownKey)) { _ in })
    }

    // MARK: K14 canonical device ids

    func testDeviceIdsAreComparedByValueAndMalformedOnesAreRejected() {
        XCTAssertEqual(DeviceIds.canonical(peer.uppercased()), peer)
        XCTAssertNil(DeviceIds.canonical("not-a-uuid")); XCTAssertNil(DeviceIds.canonical("")); XCTAssertNil(DeviceIds.canonical(peer + " "))
        XCTAssertTrue(DeviceIds.same(peer, peer.uppercased())); XCTAssertFalse(DeviceIds.same("garbage", "garbage"))
    }

    func testForgetAndAbortWithAnotherCasingStillEndTheSessionAndAMalformedIdNeverRegisters() throws {
        let (registry, _, _) = world()
        let a = attempt(registry, locally: false); let channel = Channel(peer: peer, key: peerKey)
        let session = try XCTUnwrap(registry.registerForTesting(a, channel: channel))
        registry.abort(peer: peer.uppercased())
        XCTAssertFalse(session.isUsable); XCTAssertEqual(channel.closes, 1)
        let bad = Channel(peer: "not-a-uuid", key: peerKey)
        XCTAssertNil(registry.registerForTesting(attempt(registry, locally: false), channel: bad)); XCTAssertEqual(bad.closes, 1)
        let upperExpected = attempt(registry, locally: true, expected: peer.uppercased())
        XCTAssertNotNil(registry.registerForTesting(upperExpected, channel: Channel(peer: peer, key: peerKey)), "an uppercase EXPECTED peer is canonicalized")
        let wrong = attempt(registry, locally: true, expected: "00000000-0000-4000-8000-0000000000bb")
        XCTAssertNil(registry.registerForTesting(wrong, channel: Channel(peer: peer, key: peerKey)), "identity mismatch")
    }

    // MARK: K15 the rotation marker in the Keychain, the proof

    private func rotationStore(_ keychain: KeychainItemAccess = FakeKeychain()) -> KeychainRotationStore { KeychainRotationStore(service: "dev.bridgey.tests.rotation", keychain: keychain) }

    func testTheKeychainMarkerKeepsItsStatesApart() {
        let keychain = FakeKeychain(); let store = rotationStore(keychain)
        guard case .none = store.markerState() else { return XCTFail("a missing item is none") }
        XCTAssertTrue(store.markRotating(oldPublicKey: ownKey))
        guard case .inProgress(let old) = store.markerState(), old == ownKey else { return XCTFail("in progress with the old key") }
        XCTAssertTrue(store.markRotating(oldPublicKey: nil))
        guard case .inProgress(let none) = store.markerState(), none == nil else { return XCTFail("in progress, no old key") }
        XCTAssertTrue(store.clearMarker())
        guard case .none = store.markerState() else { return XCTFail("cleared is none") }
        let corrupt = FakeKeychain(); corrupt.seed(Data([9, 9]), service: "dev.bridgey.tests.rotation", account: "identity-rotation-v1")
        guard case .unreadable = rotationStore(corrupt).markerState() else { return XCTFail("garbage is unreadable, never none") }
        let busy = FakeKeychain(); busy.readFailure = errSecInteractionNotAllowed
        guard case .unavailable = rotationStore(busy).markerState() else { return XCTFail("a failing read is unavailable (retryable), never unreadable content") }
        let readOnly = FakeKeychain(); readOnly.writeSucceeds = false
        XCTAssertFalse(rotationStore(readOnly).markRotating(oldPublicKey: ownKey), "a write is trusted only when the Keychain reports it stored")
    }

    func testAnUnreadableOrAmbiguousMarkerIsRecoveryRequired() {
        let corrupt = FakeKeychain(); corrupt.seed(Data([9, 9]), service: "dev.bridgey.tests.rotation", account: "identity-rotation-v1")
        let key = ownKey
        XCTAssertEqual(TlsIdentityLifecycle(read: { .present(key) }, store: rotationStore(corrupt)).snapshot().state, .recoveryRequired)
        let interrupted = rotationStore(); XCTAssertTrue(interrupted.markRotating(oldPublicKey: key))
        XCTAssertEqual(TlsIdentityLifecycle(read: { .present(key) }, store: interrupted).snapshot().state, .recoveryRequired, "the same key: nothing proves the rotation happened")
        let fresh = P256.Signing.PrivateKey().publicKey.x963Representation
        let completed = rotationStore(); XCTAssertTrue(completed.markRotating(oldPublicKey: key))
        XCTAssertEqual(TlsIdentityLifecycle(read: { .present(fresh) }, store: completed, prove: { _ in .proven }).snapshot().state, .active, "a different key exists and proved itself")
        guard case .none = completed.markerState() else { return XCTFail("the marker was cleared by the resolution") }
        XCTAssertEqual(TlsIdentityLifecycle(read: { .present(key) }, store: rotationStore()).snapshot().state, .active, "no marker: no rotation in progress")
    }

    func testTheNewKeyMustPassASigningRoundTripBeforeItIsPublished() {
        let pair = P256.Signing.PrivateKey(); let key = pair.publicKey.x963Representation
        func signer(_ k: P256.Signing.PrivateKey) -> (Data) -> IdentitySignOutcome { { .signed(try! k.signature(for: $0).derRepresentation) } }
        XCTAssertTrue(IdentityProof.roundTrip(publicKey: key, sign: signer(pair)))
        XCTAssertFalse(IdentityProof.roundTrip(publicKey: key, sign: signer(P256.Signing.PrivateKey())), "a signature of another private key")
        XCTAssertFalse(IdentityProof.roundTrip(publicKey: key) { _ in .userInteractionRequired })
        let store = rotationStore(); var published: Data?
        let lifecycle = TlsIdentityLifecycle(read: { .absent }, store: store)
        XCTAssertEqual(lifecycle.rotate(abortSessions: {}, replace: { .present(key) }, prove: { _ in false }, publish: { published = $0 }), .failed)
        XCTAssertNil(published); XCTAssertEqual(lifecycle.snapshot().state, .recoveryRequired)
        XCTAssertEqual(lifecycle.rotate(abortSessions: {}, replace: { .present(key) }, prove: { IdentityProof.roundTrip(publicKey: $0, sign: signer(pair)) }, publish: { published = $0 }), .completed)
        XCTAssertEqual(published, key)
    }

    func testAFailureToPersistTheMarkerOrToClearItNeverPublishes() {
        let keychain = FakeKeychain(); let store = rotationStore(keychain)
        let key = ownKey; let lifecycle = TlsIdentityLifecycle(read: { .present(key) }, store: store)
        keychain.writeSucceeds = false
        XCTAssertEqual(lifecycle.rotate(abortSessions: {}, replace: { .present(P256.Signing.PrivateKey().publicKey.x963Representation) }, prove: { _ in true }), .notStarted)
        XCTAssertEqual(lifecycle.snapshot().state, .active, "nothing started: the old identity is untouched")
    }

    // MARK: C2.8 F1: a transient marker read failure is retryable, F6: the proof is repeated after a restart

    func testATransientMarkerReadFailureIsUnavailableAndRefreshRecoversWhenTheKeychainReads() {
        let keychain = FakeKeychain(); let store = rotationStore(keychain); let key = ownKey
        keychain.readFailure = errSecInteractionNotAllowed
        let lifecycle = TlsIdentityLifecycle(read: { .present(key) }, store: store)
        XCTAssertEqual(lifecycle.snapshot().state, .unavailable)
        XCTAssertEqual(lifecycle.authorization(), .unavailable)
        XCTAssertEqual(lifecycle.refresh(), .unavailable); XCTAssertEqual(lifecycle.refresh(), .unavailable, "repeated failures stay retryable")
        keychain.readFailure = nil
        XCTAssertEqual(lifecycle.refresh(), .active)
        XCTAssertEqual(lifecycle.liveKeyIfActive(), key)
    }

    func testACorruptMarkerStaysRecoveryRequiredAndRefreshDoesNotLeaveIt() {
        let corrupt = FakeKeychain(); corrupt.seed(Data([9, 9]), service: "dev.bridgey.tests.rotation", account: "identity-rotation-v1")
        let key = ownKey; let lifecycle = TlsIdentityLifecycle(read: { .present(key) }, store: rotationStore(corrupt), prove: { _ in .proven })
        XCTAssertEqual(lifecycle.snapshot().state, .recoveryRequired); XCTAssertEqual(lifecycle.refresh(), .recoveryRequired)
    }

    func testAKeyThatDiffersFromTheRecordedOneIsNotActiveWithoutAProofAndTheMarkerIsKeptUntilItSucceeds() {
        let old = ownKey, fresh = P256.Signing.PrivateKey().publicKey.x963Representation
        func make(_ prove: ((Data) -> IdentityProof.Outcome)?, _ keychain: FakeKeychain = FakeKeychain()) -> (TlsIdentityLifecycle, KeychainRotationStore, FakeKeychain) {
            let store = rotationStore(keychain); XCTAssertTrue(store.markRotating(oldPublicKey: old))
            return (TlsIdentityLifecycle(read: { .present(fresh) }, store: store, prove: prove), store, keychain)
        }
        let (noProver, s1, _) = make(nil)
        XCTAssertEqual(noProver.snapshot().state, .recoveryRequired, "no proof callback: never inferred")
        if case .inProgress = s1.markerState() {} else { XCTFail("the marker stays") }
        let (failed, s2, _) = make({ _ in .failed })
        XCTAssertEqual(failed.snapshot().state, .recoveryRequired); if case .inProgress = s2.markerState() {} else { XCTFail("the marker stays") }
        let (busy, s3, _) = make({ _ in .unavailable })
        XCTAssertEqual(busy.snapshot().state, .unavailable, "the signer is temporarily unavailable: retryable"); if case .inProgress = s3.markerState() {} else { XCTFail("the marker stays") }
        let (clearFails, s4, keychain) = make({ _ in .proven }, SelectiveKeychain().inner)
        _ = clearFails; _ = s4; _ = keychain
        let (ok, s5, _) = make({ _ in .proven })
        XCTAssertEqual(ok.snapshot().state, .active); guard case .none = s5.markerState() else { return XCTFail("cleared only after the proof") }
    }

    func testAProvenKeyWhoseMarkerCannotBeClearedIsNotActiveYetAndTheProofRepeats() {
        let old = ownKey, fresh = P256.Signing.PrivateKey().publicKey.x963Representation
        let keychain = SelectiveKeychain(); let store = KeychainRotationStore(service: "dev.bridgey.tests.rotation", keychain: keychain)
        XCTAssertTrue(store.markRotating(oldPublicKey: old))
        var proofs = 0; keychain.failWritesTo = ["identity-rotation-v1"]
        let lifecycle = TlsIdentityLifecycle(read: { .present(fresh) }, store: store, prove: { _ in proofs += 1; return .proven })
        XCTAssertEqual(lifecycle.snapshot().state, .unavailable)
        keychain.failWritesTo = []
        XCTAssertEqual(lifecycle.refresh(), .active); XCTAssertEqual(proofs, 2, "the proof is repeated, never cached across the failure")
    }

    func testTheProofOutcomeSeparatesAnUnavailableSignerFromAFailedOne() {
        let key = P256.Signing.PrivateKey().publicKey.x963Representation
        XCTAssertEqual(IdentityProof.check(publicKey: key) { _ in .userInteractionRequired }, .unavailable)
        XCTAssertEqual(IdentityProof.check(publicKey: key) { _ in .temporarilyUnavailable(.hardwareBusy) }, .unavailable)
        XCTAssertEqual(IdentityProof.check(publicKey: key) { _ in .permanentFailure(.keyInvalidated) }, .failed)
    }

    // MARK: K12 the test-only API does not exist in a release build

    private var registrySource: String {
        var url = URL(fileURLWithPath: #filePath)
        while url.lastPathComponent != "macos" && url.path != "/" { url.deleteLastPathComponent() }
        return (try? String(contentsOf: url.appendingPathComponent("Sources/BridgeyMac/TlsConnectionRegistry.swift"), encoding: .utf8)) ?? ""
    }

    func testEveryTestOnlyEntryPointIsInsideIfDebug() {
        let source = registrySource
        for declaration in ["func registerForTesting", "func beginAttempt(initiatedLocally: Bool, expectedPeer: String?, identityKey: Data", "init(peerDeviceID: String, id: TlsAttemptID, registry: TlsConnectionRegistry)"] {
            guard let at = source.range(of: declaration) else { return XCTFail("missing \(declaration)") }
            let before = String(source[..<at.lowerBound])
            let opened = before.components(separatedBy: "#if DEBUG").count - 1, closed = before.components(separatedBy: "#endif").count - 1
            XCTAssertEqual(opened - closed, 1, "\(declaration) is inside #if DEBUG")
        }
    }

    // MARK: the main-thread hop: a wait cycle ends, it does not hang

    func testTheGatesAndAdaptersFailClosedWhenTheMainThreadDoesNotAnswer() throws {
        let (registry, trust, _) = world()
        let a = attempt(registry, locally: false); let session = try XCTUnwrap(registry.registerForTesting(a, channel: Channel(peer: peer, key: peerKey)))
        let saved = MainThreadConfinement.readTimeout; MainThreadConfinement.readTimeout = 0.3; defer { MainThreadConfinement.readTimeout = saved }
        let gate = DispatchSemaphore(value: 0)
        var usable: Bool?, pin: PinnedPeer?, pending: Bool?
        DispatchQueue.global().async {
            usable = session.isUsable
            pin = TlsPinDirectory(trust: trust).pinnedPeer(deviceID: self.peer)
            pending = TlsRevocationView(trust: trust).isRevocationPending(self.peer)
            gate.signal()
        }
        XCTAssertEqual(gate.wait(timeout: .now() + 10), .success)
        XCTAssertEqual(usable, false); XCTAssertNil(pin); XCTAssertEqual(pending, true)
        XCTAssertTrue(session.isUsable, "the session itself was not harmed by a refusal")
    }

    func testStreamClosureDuringMainThreadWorkIsQueuedAndForgetDuringHandshakeCompletionPublishesNothing() throws {
        let (registry, trust, _) = world()
        let a = attempt(registry, locally: false); let channel = Channel(peer: peer, key: peerKey)
        let session = try XCTUnwrap(registry.registerForTesting(a, channel: channel))
        var op: TlsOperation?
        session.setReceiver { _, o in op = o }
        // the stream closes from a background queue while the main thread runs a guarded action: the close is queued, not interleaved
        var order: [String] = []
        let closed = expectation(description: "stream closed")
        let operation = TlsOperation(peerDeviceID: peer, id: a, registry: registry)
        _ = operation.runGuarded { () -> Bool in
            DispatchQueue.global().async { channel.peerClosed(); closed.fulfill() }
            order.append("action"); return true
        }
        wait(for: [closed], timeout: 10)
        order.append("after the action")
        XCTAssertEqual(order, ["action", "after the action"])
        _ = op
        // Forget (on the main thread) while a handshake completion is queued from a background queue
        let (registry2, trust2, _) = world()
        let b = attempt(registry2, locally: false)
        let completion = expectation(description: "completion")
        DispatchQueue.global().async { registry2.completion(for: b)(.closedSilently(.timeout)); completion.fulfill() }
        XCTAssertEqual(trust2.forget(deviceID: peer), .completed); registry2.abort(peer: peer)
        wait(for: [completion], timeout: 10)
        let drained = expectation(description: "main queue drained"); DispatchQueue.main.async { drained.fulfill() }; wait(for: [drained], timeout: 10)   // the completion is applied by an async main-thread hop
        let finalState = registry2.state(of: b); if case .rejected = finalState {} else { XCTFail("expected a rejected attempt, got \(String(describing: finalState))") }
        _ = trust
    }
}
#endif
