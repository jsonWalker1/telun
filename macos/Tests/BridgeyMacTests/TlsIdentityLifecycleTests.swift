#if DEBUG   // uses the DEBUG-only test seam of the registry; compiled out of release test runs
import CryptoKit
import Foundation
import TelunTlsAuth
import XCTest
@testable import BridgeyMac

/// C2.4 (L1) on macOS: the identity lifecycle against the TLS registry, the signer, Forget and a restart, with the real MacTrustRegistry (fake Keychain). The Secure Enclave
/// exists only on hardware, so "the key" is a CryptoKit key held by a fake identity whose replacement can fail at each step. Everything is confined to the main thread (as
/// MacTrustRegistry and MacIdentity are), so a competing action is placed deterministically INSIDE a step: inside the replacement, inside a signature, inside Forget.
final class TlsIdentityLifecycleTests: XCTestCase {
    private let low = "00000000-0000-4000-8000-000000000001"
    private let peer = "abcdefab-1111-4aaa-8bbb-cccccccccccc"
    private let peerKey = P256.Signing.PrivateKey()
    private let message = Data("tls-auth-context".utf8)

    private final class FakeIdentity {
        var pair: P256.Signing.PrivateKey?
        var failBeforeDelete = false, failAfterDelete = false
        var replaceCalls = 0
        var inReplace: (() -> Void)?
        init(_ pair: P256.Signing.PrivateKey?) { self.pair = pair }
        var key: Data? { pair?.publicKey.x963Representation }
        func read() -> IdentityRead { key.map(IdentityRead.present) ?? .absent }
        var readOverride: IdentityRead?
        func replace() -> Bool {
            replaceCalls += 1
            inReplace?()
            if failBeforeDelete { return false }
            pair = nil
            if failAfterDelete { return false }
            pair = P256.Signing.PrivateKey()
            return true
        }
        func sign(_ message: Data) -> IdentitySignOutcome { .signed(try! pair!.signature(for: message).derRepresentation) }
    }
    private final class Store: TlsRotationStore {
        var stored: TlsRotationMarkerStub?
        var failMark = false, failClear = false
        func markerState() -> TlsRotationMarkerState { if unreadable { return .unreadable }; return stored.map { .inProgress(old: $0.oldPublicKey) } ?? .none }
        var unreadable = false
        func markRotating(oldPublicKey: Data?) -> Bool { if failMark { return false }; stored = TlsRotationMarkerStub(oldPublicKey: oldPublicKey); return true }
        func clearMarker() -> Bool { if failClear { return false }; stored = nil; return true }
    }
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
    private final class Sink: TlsSessionSink {
        var log: [String] = []
        func sessionRegistered(_ session: TlsSession) { log.append("R") }
        func sessionEnded(_ session: TlsSession, reason: TlsEnd) { log.append("E:\(reason)") }
    }

    private final class World {
        let identity: FakeIdentity, store = Store(), sink = Sink()
        let trust: MacTrustRegistry
        let lifecycle: TlsIdentityLifecycle
        let registry: TlsConnectionRegistry
        init(key: P256.Signing.PrivateKey?, peerKey: P256.Signing.PrivateKey, peer: String, low: String, store: Store? = nil) {
            identity = FakeIdentity(key)
            let s = store ?? self.store
            trust = MacTrustRegistry(service: "dev.bridgey.tests.tlsidentity", migrating: [], revocations: nil, keychain: FakeKeychain())
            _ = trust.replacePin(deviceID: peer, expected: .absent, identityKey: peerKey.publicKey.x963Representation.base64EncodedString(), name: "Phone", verifiedPlatform: "android", at: Date())
            let identity = self.identity
            lifecycle = TlsIdentityLifecycle(read: { identity.read() }, store: s)
            let lifecycle = self.lifecycle, trust = self.trust
            registry = TlsConnectionRegistry(environment: .init(localDeviceID: low, pins: TlsPinDirectory(trust: trust), revocations: TlsRevocationView(trust: trust),
                                                                  identity: lifecycle, trustGeneration: { trust.trustGeneration(of: $0) }))
            registry.sink = sink
        }
    }

    private func world(_ key: P256.Signing.PrivateKey? = P256.Signing.PrivateKey()) -> World { World(key: key, peerKey: peerKey, peer: peer, low: low) }

    private func attempt(_ w: World) -> TlsAttemptID {
        let id = w.registry.beginAttempt(initiatedLocally: false, expectedPeer: nil, identityKey: w.identity.key ?? Data(count: 65)) { _ in }
        XCTAssertTrue(w.registry.markAuthenticating(id))
        return id
    }
    private func session(_ w: World) throws -> (TlsSession, Channel, TlsAttemptID) {
        let id = attempt(w); let channel = Channel(peer: peer, key: peerKey.publicKey.x963Representation)
        return (try XCTUnwrap(w.registry.registerForTesting(id, channel: channel)), channel, id)
    }
    private func rotate(_ w: World, replace: (() -> IdentityRead)? = nil) -> TlsIdentityLifecycle.Result {
        w.lifecycle.rotate(abortSessions: { w.registry.abortAll() }, replace: replace ?? { w.identity.replace() ? w.identity.read() : .unavailable })
    }
    private func signer(_ w: World) throws -> TlsIdentitySigner {
        let identity = w.identity
        return try XCTUnwrap(TlsIdentitySigner(testPublicKeyBase64: w.identity.key!.base64EncodedString(), lifecycle: w.lifecycle) { identity.sign($0) })
    }

    // MARK: states

    func testTheInitialStateFollowsTheKey() {
        XCTAssertEqual(world().lifecycle.snapshot().state, .active)
        XCTAssertEqual(world(nil).lifecycle.snapshot().state, .recoveryRequired, "a lost identity needs the explicit Reset")
        XCTAssertNil(world(nil).lifecycle.liveKeyIfActive())
    }

    func testAResetFromALostIdentityReachesActiveWithANewKey() {
        let w = world(nil)
        XCTAssertEqual(rotate(w), .completed)
        XCTAssertEqual(w.lifecycle.snapshot().state, .active)
        XCTAssertNotNil(w.lifecycle.liveKeyIfActive())
        XCTAssertNil(w.store.stored, "the marker is gone")
    }

    // MARK: registration, use, signing during rotation

    func testARegistrationDuringTheReplacementIsRejectedAndAnExistingSessionEnds() throws {
        let w = world(); let (session, channel, id) = try session(w)
        let lateChannel = Channel(peer: peer, key: peerKey.publicKey.x963Representation)
        var late: TlsAttemptID?, lateResult: TlsSession?, usableDuring: Bool?, stateDuring: TlsIdentityState?
        w.identity.inReplace = { [unowned self] in                       // the key is being replaced right now
            stateDuring = w.lifecycle.snapshot().state
            late = attempt(w)
            lateResult = w.registry.registerForTesting(late!, channel: lateChannel)
            usableDuring = session.isUsable
        }
        XCTAssertEqual(rotate(w), .completed)
        XCTAssertEqual(stateDuring, .rotating)
        XCTAssertNil(lateResult, "no registration passes during the replacement")
        XCTAssertEqual(w.registry.state(of: late!), .rejected(.identityRotating))
        XCTAssertEqual(lateChannel.closes, 1)
        XCTAssertEqual(usableDuring, false)
        XCTAssertEqual(channel.closes, 1, "the old session did not survive: ended once, by the abort")
        XCTAssertFalse(session.isUsable)
        XCTAssertEqual(w.registry.state(of: id), .closed(.aborted))
        // After the rotation a new attempt that started with the new key registers.
        let fresh = w.registry.beginAttempt(initiatedLocally: false, expectedPeer: nil, identityKey: w.identity.key!) { _ in }
        XCTAssertTrue(w.registry.markAuthenticating(fresh))
        XCTAssertNotNil(w.registry.registerForTesting(fresh, channel: Channel(peer: peer, key: peerKey.publicKey.x963Representation)))
    }

    func testAnAttemptThatStartedWithTheOldKeyCannotRegisterAfterTheRotation() {
        let w = world(); let old = attempt(w)
        XCTAssertEqual(rotate(w), .completed)
        let channel = Channel(peer: peer, key: peerKey.publicKey.x963Representation)
        XCTAssertNil(w.registry.registerForTesting(old, channel: channel))
        XCTAssertEqual(channel.closes, 1)
    }

    func testSigningDuringTheRotationIsRefusedAndASignatureStartedBeforeItIsDiscarded() throws {
        let w = world(); let s = try signer(w)
        guard case .signed = s.sign(message, interaction: .forbidden) else { return XCTFail("signs while ACTIVE") }
        var during: SignOutcome?
        w.identity.inReplace = { during = s.sign(self.message, interaction: .forbidden) }
        XCTAssertEqual(rotate(w), .completed)
        XCTAssertEqual(during, .temporarilyUnavailable(.notYetAvailable))
        // A signature that is being made when the rotation starts (and finishes) is not returned.
        let w2 = world()
        var slow: TlsIdentitySigner!
        let oldPair = w2.identity.pair!
        slow = TlsIdentitySigner(testPublicKeyBase64: w2.identity.key!.base64EncodedString(), lifecycle: w2.lifecycle) { [unowned self] message in
            XCTAssertEqual(rotate(w2), .completed)                         // the whole rotation happens inside the signature
            return .signed(try! oldPair.signature(for: message).derRepresentation)   // the in-flight operation still holds the old private key
        }
        XCTAssertEqual(slow.sign(message, interaction: .forbidden), .permanentFailure(.keyInvalidated))
    }

    func testAnOldSignerCannotSignAfterTheRotationAndANewOneAdvertisesAndSignsTheNewKey() throws {
        let w = world(); let old = try signer(w); let oldKey = old.publicKey
        XCTAssertEqual(rotate(w), .completed)
        XCTAssertEqual(old.sign(message, interaction: .forbidden), .permanentFailure(.keyInvalidated))
        let fresh = try signer(w)
        XCTAssertNotEqual(fresh.publicKey, oldKey)
        XCTAssertEqual(fresh.publicKey, w.identity.key)
        guard case .signed = fresh.sign(message, interaction: .forbidden) else { return XCTFail("the new signer signs") }
        // No signer can be built while the identity changes.
        var duringRotation: TlsIdentitySigner?
        w.identity.inReplace = { duringRotation = TlsIdentitySigner(testPublicKeyBase64: oldKey.base64EncodedString(), lifecycle: w.lifecycle) { _ in .signed(Data()) } }
        _ = rotate(w)
        XCTAssertNil(duringRotation)
    }

    // MARK: resets and Forget

    func testTwoResetRequestsReplaceTheKeyOnce() {
        let w = world(); var second: TlsIdentityLifecycle.Result?
        w.identity.inReplace = { second = self.rotate(w) }               // a second request arrives while the first one replaces the key
        XCTAssertEqual(rotate(w), .completed)
        XCTAssertEqual(second, .alreadyRotating)
        XCTAssertEqual(w.identity.replaceCalls, 1)
    }

    func testAForgetDuringTheRotationLeavesNothingUsableAndTheRotationCompletes() throws {
        let w = world(); let (session, channel, _) = try session(w)
        w.identity.inReplace = { [unowned self] in
            XCTAssertEqual(w.trust.forget(deviceID: peer), .completed)
            w.registry.abort(peer: peer)
        }
        XCTAssertEqual(rotate(w), .completed)
        XCTAssertEqual(w.lifecycle.snapshot().state, .active)
        XCTAssertFalse(session.isUsable)
        XCTAssertEqual(channel.closes, 1)
    }

    // MARK: failures

    func testAFailureToRemoveTheOldKeyEndsInRecoveryAndAnExplicitRetryCanSucceed() throws {
        let w = world(); let (session, _, _) = try session(w)
        w.identity.failBeforeDelete = true
        XCTAssertEqual(rotate(w), .failed)
        XCTAssertEqual(w.lifecycle.snapshot().state, .recoveryRequired, "never back to ACTIVE with the old identity")
        XCTAssertNil(w.lifecycle.liveKeyIfActive())
        XCTAssertFalse(session.isUsable)
        XCTAssertNil(w.registry.registerForTesting(attempt(w), channel: Channel(peer: peer, key: peerKey.publicKey.x963Representation)))
        XCTAssertNotNil(w.store.stored, "the marker stays: the outcome is not proven")
        w.identity.failBeforeDelete = false
        XCTAssertEqual(rotate(w), .completed)
        XCTAssertEqual(w.lifecycle.snapshot().state, .active)
    }

    func testAFailureToCreateTheNewKeyEndsInRecovery() {
        let w = world(); w.identity.failAfterDelete = true
        XCTAssertEqual(rotate(w), .failed)
        XCTAssertEqual(w.lifecycle.snapshot().state, .recoveryRequired)
        XCTAssertNil(w.identity.key)
        XCTAssertNil(w.lifecycle.liveKeyIfActive())
    }

    func testAFailureToRecordTheIntentStartsNothing() {
        let w = world(); w.store.failMark = true
        XCTAssertEqual(rotate(w), .notStarted)
        XCTAssertEqual(w.identity.replaceCalls, 0)
        XCTAssertEqual(w.lifecycle.snapshot().state, .active, "nothing changed")
        XCTAssertNotNil(w.lifecycle.liveKeyIfActive())
    }

    func testAFailureToSaveTheNewIdentityEndsInRecoveryAndARestartResolvesIt() {
        let w = world(); w.store.failClear = true
        XCTAssertEqual(rotate(w), .failed)
        XCTAssertEqual(w.lifecycle.snapshot().state, .recoveryRequired)
        w.store.failClear = false
        let identity = w.identity
        let restarted = TlsIdentityLifecycle(read: { identity.read() }, store: w.store, prove: { _ in .proven })   // the application starts again
        XCTAssertEqual(restarted.snapshot().state, .active, "the key differs from the recorded one: the new identity is ACTIVE")
        XCTAssertNil(w.store.stored)
    }

    func testARestartAfterAnInterruptedRotationResolvesOnlyWhenTheEvidenceIsUnambiguous() {
        let oldKey = P256.Signing.PrivateKey().publicKey.x963Representation, newKey = P256.Signing.PrivateKey().publicKey.x963Representation
        func restart(_ live: Data?, _ marker: TlsRotationMarkerStub?) -> (TlsIdentityState, Store) {
            let store = Store(); store.stored = marker
            return (TlsIdentityLifecycle(read: { live.map(IdentityRead.present) ?? .absent }, store: store, prove: { _ in .proven }).snapshot().state, store)
        }
        XCTAssertEqual(restart(oldKey, TlsRotationMarkerStub(oldPublicKey: oldKey)).0, .recoveryRequired, "the same key: the rotation did not happen, and the identity is not proven")
        XCTAssertEqual(restart(nil, TlsRotationMarkerStub(oldPublicKey: oldKey)).0, .recoveryRequired, "no key at all")
        let (state, store) = restart(newKey, TlsRotationMarkerStub(oldPublicKey: oldKey))
        XCTAssertEqual(state, .active, "a different key exists: the rotation completed"); XCTAssertNil(store.stored)
        XCTAssertEqual(restart(newKey, TlsRotationMarkerStub(oldPublicKey: nil)).0, .active, "the device had no key before and has one now")
    }

    func testNoOldSessionSurvivesACompletedRotation() throws {
        let w = world()
        let attempts = [false, true, false].map { locally -> (TlsAttemptID, Channel) in
            let id = w.registry.beginAttempt(initiatedLocally: locally, expectedPeer: nil, identityKey: w.identity.key!) { _ in }
            XCTAssertTrue(w.registry.markAuthenticating(id))
            return (id, Channel(peer: peer, key: peerKey.publicKey.x963Representation))
        }
        let sessions = attempts.compactMap { w.registry.registerForTesting($0.0, channel: $0.1) }
        XCTAssertEqual(sessions.filter(\.isUsable).count, 1, "one winner, the others were closed by arbitration")
        XCTAssertEqual(rotate(w), .completed)
        XCTAssertTrue(sessions.allSatisfy { !$0.isUsable })
        XCTAssertTrue(attempts.allSatisfy { $0.1.closes == 1 }, "every channel is closed exactly once")
        XCTAssertEqual(w.sink.log.filter { $0 == "R" }.count, w.sink.log.filter { $0.hasPrefix("E:") }.count, "every published session was ended")
    }
}
#endif
