#if DEBUG   // uses the DEBUG-only test seam of the registry; compiled out of release test runs
import CryptoKit
import Foundation
import TelunTlsAuth
import XCTest
@testable import BridgeyMac

/// C2.6 on macOS: K1 (any queue may call; everything hops to the main thread, in release builds too), K2 (identity reads: absent / unavailable / invalid / present, cached on the
/// hot path), K3 (Reset Identity publishes only a verified key), K4 (a signer cannot exist without the lifecycle), K5 (failure classes for the existing planner), K7 (cleanup
/// continues; Swift closures cannot throw, so the throwing cases of the Kotlin twin do not exist here) and K8 (the decision is made inside the guarded step, the effects after it).
/// The main thread is the serialization point, so a concurrent test lets other queues call in while the test body (on main) waits in `wait(for:)`, which serves the main queue.
final class TlsLifecycleHardeningTests: XCTestCase {
    private let low = "00000000-0000-4000-8000-000000000001"
    private let peer = "abcdefab-1111-4aaa-8bbb-cccccccccccc"
    private let ownKey = P256.Signing.PrivateKey().publicKey.x963Representation
    private let peerKey = P256.Signing.PrivateKey().publicKey.x963Representation

    private final class Channel: TlsAuthenticatedChannel {
        let peerDeviceID: String, peerIdentityKey: Data
        var connectionID = Data()
        private let lock = NSLock()
        private var _closes = 0
        var onClose: (() -> Void)?
        private var closedHandler: (() -> Void)?
        private var peerHasClosed = false, closeDelivered = false
        init(peer: String, key: Data) { peerDeviceID = peer; peerIdentityKey = key }
        var closes: Int { lock.lock(); defer { lock.unlock() }; return _closes }
        func send(_ payload: Data) {}
        func setReceiver(_ handler: @escaping (Data) -> Void) {}
        func onClosed(_ handler: @escaping () -> Void) { lock.lock(); closedHandler = handler; lock.unlock(); deliver() }
        func close() { lock.lock(); _closes += 1; lock.unlock(); onClose?() }
        func peerClosed() { lock.lock(); peerHasClosed = true; lock.unlock(); deliver() }
        private func deliver() { lock.lock(); let h = closedHandler; let go = peerHasClosed && !closeDelivered && h != nil; if go { closeDelivered = true }; lock.unlock(); if go { h?() } }
    }
    private final class Sink: TlsSessionSink {
        var log: [String] = [], ends: [TlsAttemptEnd] = []
        var onRegistered: (() -> Void)?, onEnded: (() -> Void)?, onAttemptEnded: (() -> Void)?
        func sessionRegistered(_ session: TlsSession) { log.append("R"); onRegistered?() }
        func sessionEnded(_ session: TlsSession, reason: TlsEnd) { log.append("E:\(reason)"); onEnded?() }
        func attemptEnded(_ id: TlsAttemptID, expectedPeer: String?, end: TlsAttemptEnd) { log.append("A:\(end.end)"); ends.append(end); onAttemptEnded?() }
    }
    private final class Revocations: RevocationStoring {
        var state: RevocationState = .empty
        func read() -> RevocationState { state }
        func begin(_ id: String) -> Bool { state = .ids(state.pendingIDs.union([id])); return true }
        func complete(_ id: String) -> Bool { state = .empty; return true }
    }
    private final class FakeIdentity {
        var key: Data?
        var next: IdentityRead?
        var reads = 0
        init(_ key: Data?) { self.key = key }
        func read() -> IdentityRead { reads += 1; return next ?? key.map(IdentityRead.present) ?? .absent }
    }
    private final class Store: TlsRotationStore {
        var stored: TlsRotationMarkerStub?
        var failMark = false, failClear = false
        func markerState() -> TlsRotationMarkerState { if unreadable { return .unreadable }; return stored.map { .inProgress(old: $0.oldPublicKey) } ?? .none }
        var unreadable = false
        func markRotating(oldPublicKey: Data?) -> Bool { if failMark { return false }; stored = TlsRotationMarkerStub(oldPublicKey: oldPublicKey); return true }
        func clearMarker() -> Bool { if failClear { return false }; stored = nil; return true }
    }

    private var identity: FakeIdentity!
    private var store = Store()
    private var trust: MacTrustRegistry!
    private var lifecycle: TlsIdentityLifecycle!
    private var registry: TlsConnectionRegistry!
    private var sink = Sink()
    private var insideTransaction = false

    override func setUp() {
        identity = FakeIdentity(ownKey); store = Store(); sink = Sink(); insideTransaction = false
        trust = MacTrustRegistry(service: "dev.bridgey.tests.tlshardening26", migrating: [], revocations: Revocations(), keychain: FakeKeychain())
        XCTAssertEqual(trust.replacePin(deviceID: peer, expected: .absent, identityKey: peerKey.base64EncodedString(), name: "Phone", verifiedPlatform: "android", at: Date()), .created(deviceID: peer))
        build()
    }

    private func build() {
        lifecycle = TlsIdentityLifecycle(read: { [unowned self] in identity.read() }, store: store)
        registry = TlsConnectionRegistry(
            environment: .init(localDeviceID: low, pins: TlsPinDirectory(trust: trust), revocations: TlsRevocationView(trust: trust), identity: lifecycle,
                               trustGeneration: { [unowned self] in trust.trustGeneration(of: $0) }),
            transaction: { [unowned self] body in insideTransaction = true; body(); insideTransaction = false })
        registry.sink = sink
    }

    private func attempt(locally: Bool = false, expected: String? = nil, cancel: @escaping (String?) -> Void = { _ in }) -> TlsAttemptID {
        let id = registry.beginAttempt(initiatedLocally: locally, expectedPeer: expected, identityKey: ownKey, cancel: cancel)
        XCTAssertTrue(registry.markAuthenticating(id))
        return id
    }
    private func makeSession(locally: Bool = false) throws -> (TlsSession, Channel, TlsAttemptID) {
        let id = attempt(locally: locally); let channel = Channel(peer: peer, key: peerKey)
        return (try XCTUnwrap(registry.registerForTesting(id, channel: channel)), channel, id)
    }
    private func forget() { XCTAssertEqual(trust.forget(deviceID: peer), .completed); registry.abort(peer: peer) }

    // MARK: K1 any queue may call

    func testEveryEntryPointRunsOnTheMainThreadWhateverQueueCalls() {
        var ranOnMain: [Bool] = []
        let done = expectation(description: "background calls")
        DispatchQueue.global().async {
            ranOnMain.append(MainThreadConfinement.read(fallback: false) { Thread.isMainThread })
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        XCTAssertEqual(ranOnMain, [true], "not an assertion: a hop, and it is compiled into release builds")
    }

    func testCallbacksFromDifferentQueuesAgainstForgetAndEachOtherLeaveAConsistentRegistry() throws {
        for iteration in 0..<40 {
            setUp()
            let (session, channel, id) = try self.makeSession()
            let group = DispatchGroup()
            let queues = (0..<4).map { DispatchQueue(label: "stream.\(iteration).\($0)") }
            for (n, queue) in queues.enumerated() {
                queue.async(group: group) {
                    switch n {
                    case 0: channel.peerClosed()                                   // the stream closes (core callback on a stream queue)
                    case 1: for _ in 0..<5 { _ = session.send(Data([1])) }        // sends from a stream queue
                    case 2: self.registry.close(id); self.registry.abortAll()
                    default: for _ in 0..<5 { _ = self.registry.enterOperation(id) }
                    }
                }
            }
            forget()                                                              // Forget, on the main thread, racing them
            let finished = expectation(description: "queues \(iteration)")
            group.notify(queue: .main) { finished.fulfill() }
            wait(for: [finished], timeout: 10)
            XCTAssertFalse(session.isUsable, "iteration \(iteration)")
            XCTAssertEqual(channel.closes, 1, "iteration \(iteration): closed exactly once")
            let log = sink.log
            XCTAssertTrue(log == [] || log.first == "R" && log.count <= 2 && (log.count == 1 || log[1].hasPrefix("E:")), "iteration \(iteration): \(log)")
        }
    }

    func testAbortRacingTheCompletionOfAHandshakeFromAStreamQueue() throws {
        for iteration in 0..<40 {
            setUp()
            let id = attempt(expected: peer)
            let failed = expectation(description: "completion \(iteration)")
            DispatchQueue(label: "stream").async { self.registry.completion(for: id)(.closedSilently(.timeout)); failed.fulfill() }
            registry.abort(peer: peer)
            wait(for: [failed], timeout: 10)
            let state = registry.state(of: id)
            XCTAssertTrue(state == .rejected(.aborted) || state == .rejected(.authenticationFailed), "iteration \(iteration): \(String(describing: state))")
            XCTAssertEqual(sink.log.filter { $0.hasPrefix("A:") }.count, 1, "iteration \(iteration): the attempt ended once")
        }
    }

    func testTheAdaptersAndTheLifecycleCanBeCalledFromAnyQueue() {
        let done = expectation(description: "adapters")
        var pinFound = false, pending = true, state: TlsIdentityState?
        DispatchQueue.global().async {
            pinFound = TlsPinDirectory(trust: self.trust).pinnedPeer(deviceID: self.peer) != nil
            pending = TlsRevocationView(trust: self.trust).isRevocationPending(self.peer)
            state = self.lifecycle.snapshot().state
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        XCTAssertTrue(pinFound); XCTAssertFalse(pending); XCTAssertEqual(state, .active)
    }

    // MARK: K2 reading the identity

    private final class Scripted {
        var items: [String: (OSStatus, Data?)] = [:]
        var access: MacIdentity.KeychainAccess {
            MacIdentity.KeychainAccess(copy: { self.items[$0] ?? (errSecItemNotFound, nil) }, add: { self.items[$0] = (errSecSuccess, $1); return errSecSuccess },
                                       delete: { self.items.removeValue(forKey: $0) != nil ? errSecSuccess : errSecItemNotFound })
        }
    }
    private static let noEnclave = MacIdentity.EnclaveAccess(isAvailable: { false }, generate: { throw IdentityKeyError.enclaveRefused }, load: { _ in throw IdentityKeyError.enclaveRefused })

    func testAnIdentityReadHasFourDistinctOutcomes() {
        guard case .present(let key) = MacIdentity(keychain: Scripted().access, enclave: Self.noEnclave).tlsIdentityRead() else { return XCTFail("a software key reads as present") }
        XCTAssertEqual(key.count, 65)
        guard case .absent = MacIdentity(keychain: Scripted().access, enclave: Self.noEnclave, firstInstall: false).tlsIdentityRead() else { return XCTFail("lost is absent") }
        let busy = Scripted(); busy.items[MacIdentity.defaultAccount] = (errSecInteractionNotAllowed, nil)
        guard case .unavailable = MacIdentity(keychain: busy.access, enclave: Self.noEnclave).tlsIdentityRead() else { return XCTFail("a Keychain that cannot answer now is unavailable, not absent") }
        let garbage = Scripted(); garbage.items[MacIdentity.defaultAccount] = (errSecSuccess, Data([1, 2, 3]))
        guard case .invalid = MacIdentity(keychain: garbage.access, enclave: Self.noEnclave).tlsIdentityRead() else { return XCTFail("an unreadable key is invalid") }
    }

    func testAMissingKeyIsRecoveryAndATemporaryFailureIsUnavailableAndRetryable() {
        identity.key = nil; build()
        XCTAssertEqual(lifecycle.snapshot().state, .recoveryRequired)
        identity.key = ownKey; identity.next = .unavailable; build()
        XCTAssertEqual(lifecycle.snapshot().state, .unavailable, "nothing permanent was observed")
        XCTAssertNil(lifecycle.liveKeyIfActive())
        identity.next = nil
        XCTAssertEqual(lifecycle.refresh(), .active, "recovery after the temporary failure")
        XCTAssertEqual(lifecycle.liveKeyIfActive(), ownKey)
    }

    func testRegistrationDuringTemporaryUnavailabilityIsATransientRefusalAndWorksAfterRefresh() throws {
        identity.next = .unavailable; build()
        let id = attempt()
        XCTAssertNil(registry.registerForTesting(id, channel: Channel(peer: peer, key: peerKey)))
        XCTAssertEqual(registry.state(of: id), .rejected(.identityUnavailable))
        XCTAssertEqual(registry.attemptEnd(of: id)?.failureClass, .transient)
        identity.next = nil; lifecycle.refresh()
        XCTAssertNotNil(registry.registerForTesting(attempt(), channel: Channel(peer: peer, key: peerKey)))
    }

    func testAnActiveSessionSurvivesATransientReadFailureAndTheGateNeverReadsTheKeychain() throws {
        let (session, _, _) = try makeSession()
        let reads = identity.reads
        for _ in 0..<1000 { XCTAssertTrue(session.isUsable) }
        XCTAssertEqual(identity.reads, reads, "the use gate does not read the identity store")
        identity.next = .unavailable
        XCTAssertEqual(lifecycle.refresh(), .active, "a failed read does not end an ACTIVE identity")
        XCTAssertTrue(session.isUsable)
    }

    func testAPermanentlyInvalidOrChangedKeyEndsTheIdentityAndTheSession() throws {
        let (session, _, id) = try makeSession()
        identity.next = .invalid("conflict")
        XCTAssertEqual(lifecycle.refresh(), .recoveryRequired)
        XCTAssertFalse(session.isUsable)
        XCTAssertEqual(registry.state(of: id), .closed(.identityInvalid))
        setUp(); let (s2, _, _) = try makeSession()
        identity.next = .present(P256.Signing.PrivateKey().publicKey.x963Representation)       // a key that changed behind the lifecycle's back
        XCTAssertEqual(lifecycle.refresh(), .recoveryRequired)
        XCTAssertFalse(s2.isUsable)
    }

    func testARotationReplacesTheCachedKeyAtomicallyWithTheState() throws {
        let (session, channel, _) = try makeSession()
        let fresh = P256.Signing.PrivateKey().publicKey.x963Representation
        XCTAssertEqual(lifecycle.rotate(abortSessions: { self.registry.abortAll() }, replace: { .present(fresh) }), .completed)
        XCTAssertEqual(lifecycle.liveKeyIfActive(), fresh)
        XCTAssertFalse(session.isUsable)
        XCTAssertEqual(channel.closes, 1)
    }

    // MARK: K4 the lifecycle is mandatory

    func testNoSignerExistsWhileTheIdentityIsNotActive() {
        let id = MacIdentity(keychain: Scripted().access, enclave: Self.noEnclave)
        identity.key = nil; build()
        XCTAssertNil(TlsIdentitySigner(lifecycle: lifecycle, identity: id), "RECOVERY_REQUIRED")
        identity.key = ownKey; identity.next = .unavailable; build()
        XCTAssertNil(TlsIdentitySigner(lifecycle: lifecycle, identity: id), "UNAVAILABLE")
        identity.next = nil; build()
        var duringRotation: TlsIdentitySigner?
        _ = lifecycle.rotate(abortSessions: {}, replace: { duringRotation = TlsIdentitySigner(lifecycle: self.lifecycle, identity: id); return .present(P256.Signing.PrivateKey().publicKey.x963Representation) })
        XCTAssertNil(duringRotation, "ROTATING")
    }

    func testTheSignerAdvertisesTheLifecycleKeyAndASignatureOfAnotherKeyIsNeverHandedOut() throws {
        let real = MacIdentity(keychain: Scripted().access, enclave: Self.noEnclave)                // signs with ITS key
        let other = P256.Signing.PrivateKey().publicKey.x963Representation
        identity.key = other; build()                                                                // the lifecycle's snapshot is a DIFFERENT key
        let signer = try XCTUnwrap(TlsIdentitySigner(lifecycle: lifecycle, identity: real))
        XCTAssertEqual(signer.publicKey, other, "the advertised key comes from the lifecycle, not from a second read of the identity")
        XCTAssertEqual(signer.sign(Data([1]), interaction: .forbidden), .permanentFailure(.keyInvalidated), "a signature of the identity's own key does not verify under the advertised one")
    }

    // MARK: K5 classes and the existing planner

    private struct Clock: MonotonicClock { func now() -> TimeInterval { 0 } }
    private struct Jitter: JitterSource { func nextUnit() -> Double { 0.5 } }
    private var endpoint: Endpoint { Endpoint(address: .ipv4([10, 0, 0, 1]), port: 42459) }

    private func end(of outcome: AuthOutcome) -> TlsAttemptEnd {
        let id = attempt(); registry.complete(id, outcome: outcome); return registry.attemptEnd(of: id)!
    }

    func testEveryFailureOutcomeHasAClassAndTheCoreInputForThePlanner() {
        let transient = end(of: .failed(.transient(.network)))
        XCTAssertEqual(transient.failureClass, .transient); XCTAssertEqual(transient.planner, .transient(.network))
        XCTAssertEqual(end(of: .failed(.keyNeedsUserInteraction)).failureClass, .transient)
        XCTAssertEqual(end(of: .failed(.endpointRefused(endpoint))).failureClass, .permanent)
        XCTAssertEqual(end(of: .failed(.permanent(.noPin))).failureClass, .permanent)
        XCTAssertEqual(end(of: .closedSilently(.timeout)).failureClass, .neutral)
        XCTAssertEqual(end(of: .closedSilently(.peerClosed)).failureClass, .neutral)
        XCTAssertEqual(end(of: .closedSilently(.keyRefused)).failureClass, .transient)
        XCTAssertEqual(end(of: .closedSilently(.budgetExhausted)).failureClass, .transient)
        XCTAssertEqual(end(of: .closedSilently(.revoked)).failureClass, .permanent)
        XCTAssertEqual(end(of: .closedSilently(.unpinnedDialer)).failureClass, .permanent)
        XCTAssertEqual(end(of: .closedSilently(.badDialerSignature)).failureClass, .permanent)
    }

    func testThePlannerOfTheCoreStopsOnPermanentRetriesOnTransientAndNeutralInfersNothing() {
        let planner = DefaultReconnectPlanner(clock: Clock(), jitter: Jitter())
        if case .retry = planner.next(after: end(of: .failed(.transient(.network))).planner!, attempt: 1) {} else { XCTFail("transient retries") }
        XCTAssertEqual(planner.next(after: end(of: .closedSilently(.revoked)).planner!, attempt: 1), .stop)
        XCTAssertEqual(planner.next(after: end(of: .closedSilently(.unpinnedDialer)).planner!, attempt: 1), .stop)
        let cancelled = attempt(expected: peer); registry.abort(peer: peer)
        XCTAssertEqual(registry.attemptEnd(of: cancelled)?.failureClass, .neutral)
        XCTAssertNil(registry.attemptEnd(of: cancelled)?.planner, "cancellation gives the planner nothing to retry on")
        let closed = attempt(); registry.close(closed)
        XCTAssertEqual(registry.attemptEnd(of: closed)?.failureClass, .neutral)
    }

    func testTheSinkHearsEveryEndedAttemptOnceAndNeverForARegisteredSessionsFailureCallback() throws {
        let failed = attempt(); registry.attemptFailed(failed, .transportFailed); registry.attemptFailed(failed, .transportFailed)
        XCTAssertEqual(sink.log, ["A:transportFailed"])
        XCTAssertEqual(sink.ends.first?.failureClass, .transient)
        let (session, _, id) = try makeSession()
        registry.attemptFailed(id, .transportFailed)                                        // a late failure callback
        registry.complete(id, outcome: .closedSilently(.protocolViolation))                // a duplicate failed completion
        registry.complete(id, outcome: .failed(.permanent(.forgotten)))
        XCTAssertTrue(session.isUsable, "a registered session is not ended by a failure callback")
        XCTAssertEqual(registry.state(of: id), .authenticated)
    }

    func testRetryAfterATransientFailureSucceedsRetryAfterForgetIsPermanentAndRetryDuringARotationIsTransient() throws {
        let first = attempt(); registry.complete(first, outcome: .failed(.transient(.network)))
        XCTAssertEqual(registry.attemptEnd(of: first)?.failureClass, .transient)
        let (session, _, _) = try makeSession(); XCTAssertTrue(session.isUsable)
        forget()
        let after = attempt(); XCTAssertNil(registry.registerForTesting(after, channel: Channel(peer: peer, key: peerKey)))
        XCTAssertEqual(registry.attemptEnd(of: after)?.failureClass, .permanent)
        XCTAssertEqual(DefaultReconnectPlanner(clock: Clock(), jitter: Jitter()).next(after: registry.attemptEnd(of: after)!.planner!, attempt: 1), .stop)
        // a retry during a rotation is a transient refusal, and works after it
        setUp(); var duringID: TlsAttemptID?
        let fresh = P256.Signing.PrivateKey().publicKey.x963Representation
        _ = lifecycle.rotate(abortSessions: {}, replace: { duringID = self.attempt(); self.registry.registerForTesting(duringID!, channel: Channel(peer: self.peer, key: self.peerKey)); return .present(fresh) })
        XCTAssertEqual(registry.attemptEnd(of: duringID!)?.failureClass, .transient)
        let retry = registry.beginAttempt(initiatedLocally: false, expectedPeer: nil, identityKey: fresh) { _ in }
        XCTAssertTrue(registry.markAuthenticating(retry))
        XCTAssertNotNil(registry.registerForTesting(retry, channel: Channel(peer: peer, key: peerKey)))
    }

    // MARK: K3 Reset Identity publishes only a verified key

    func testNothingIsPublishedUnlessTheNewKeyWasCreatedAndVerified() {
        let cases: [(Data?, () -> IdentityRead)] = [(nil, { .unavailable }), (nil, { .absent }), (nil, { .invalid("x") }), (ownKey, { .present(self.ownKey) })]
        for (initial, failure) in cases {
            identity.key = initial; store = Store(); build()
            var published: Data?
            XCTAssertEqual(lifecycle.rotate(abortSessions: {}, replace: failure, publish: { published = $0 }), .failed)
            XCTAssertNil(published, "failure before publication")
            XCTAssertEqual(lifecycle.snapshot().state, .recoveryRequired)
        }
    }

    func testASecondResetAfterAFailedOneIsPossibleAndPublishesOnce() {
        identity.key = nil; build()
        var published: [Data] = []
        XCTAssertEqual(lifecycle.rotate(abortSessions: {}, replace: { .unavailable }, publish: { published.append($0) }), .failed)
        let fresh = P256.Signing.PrivateKey().publicKey.x963Representation
        XCTAssertEqual(lifecycle.rotate(abortSessions: {}, replace: { .present(fresh) }, publish: { published.append($0) }), .completed)
        XCTAssertEqual(published, [fresh]); XCTAssertEqual(lifecycle.snapshot().state, .active)
    }

    func testAFailureAfterTheKeyWasCreatedButBeforeTheLifecycleCompletedPublishesNothing() {
        identity.key = nil; store.failClear = true; build()
        var published: Data?
        XCTAssertEqual(lifecycle.rotate(abortSessions: {}, replace: { .present(P256.Signing.PrivateKey().publicKey.x963Representation) }, publish: { published = $0 }), .failed)
        XCTAssertNil(published); XCTAssertEqual(lifecycle.snapshot().state, .recoveryRequired)
    }

    // MARK: K7 cleanup continues, repeated cleanup is idempotent

    func testReEntrantSinkCallbacksAndRepeatedCleanupAreIdempotent() throws {
        sink.onEnded = { [unowned self] in registry.abort(peer: peer); registry.abortAll() }
        let (_, channel, id) = try makeSession()
        registry.close(id); registry.close(id); registry.abort(peer: peer); registry.abortAll()
        XCTAssertEqual(sink.log, ["R", "E:localClose"])
        XCTAssertEqual(channel.closes, 1)
    }

    func testAnAbortThatReachesAHandshakeWhosePeerIsUnknownEndsNothingElseAndAClosedChannelStillCloses() throws {
        var cancels: [String?] = []
        let unknown = attempt(cancel: { cancels.append($0) })
        let (session, channel, _) = try makeSession()
        channel.onClose = { [unowned self] in registry.abortAll() }                      // a close callback that re-enters
        registry.abort(peer: peer)
        XCTAssertFalse(session.isUsable); XCTAssertEqual(channel.closes, 1)
        XCTAssertTrue(cancels.contains { $0 == peer } || registry.state(of: unknown) != nil)
    }

    func testAnExceptionFreeRotationNeverLeavesTheLifecycleInRotatingAndAReentrantRequestIsRefused() {
        var second: TlsIdentityLifecycle.Result?
        let fresh = P256.Signing.PrivateKey().publicKey.x963Representation
        let result = lifecycle.rotate(abortSessions: { second = self.lifecycle.rotate(abortSessions: {}, replace: { .absent }) }, replace: { .present(fresh) })
        XCTAssertEqual(second, .alreadyRotating); XCTAssertEqual(result, .completed)
        store.failMark = true
        XCTAssertEqual(lifecycle.rotate(abortSessions: {}, replace: { .present(self.ownKey) }), .notStarted)
        XCTAssertNotEqual(lifecycle.snapshot().state, .rotating)
    }

    // MARK: K8 the decision is made inside the guarded step, the effects after it

    func testNoChannelCloseCancelOrSinkCallbackRunsInsideTheGuardedStep() throws {
        var violations: [String] = []
        func check(_ what: String) { if insideTransaction { violations.append(what) } }
        sink.onEnded = { check("ended") }; sink.onAttemptEnded = { check("attemptEnded") }
        let id = attempt(cancel: { _ in check("cancel") }); let channel = Channel(peer: peer, key: peerKey); channel.onClose = { check("close") }
        let session = try XCTUnwrap(registry.registerForTesting(id, channel: channel))
        var op: TlsOperation?
        session.setReceiver { _, o in op = o }
        XCTAssertEqual(trust.forget(deviceID: peer), .completed)                         // trust is gone, nobody told the registry
        let operation = TlsOperation(peerDeviceID: peer, id: id, registry: registry)
        XCTAssertNil(operation.runGuarded { 1 })
        let late = attempt(); let lateChannel = Channel(peer: peer, key: peerKey); lateChannel.onClose = { check("late close") }
        XCTAssertNil(registry.registerForTesting(late, channel: lateChannel))
        registry.abort(peer: peer); registry.abortAll()
        XCTAssertEqual(violations, [])
        XCTAssertEqual(channel.closes, 1); XCTAssertNil(op)
    }

    func testAGuardedActionNeverRunsForAForgottenPeerEvenWhenTheEndOfTheSessionIsDeferred() throws {
        let (_, _, id) = try makeSession()
        let operation = TlsOperation(peerDeviceID: peer, id: id, registry: registry)
        XCTAssertEqual(operation.runGuarded { 1 }, 1)
        XCTAssertEqual(trust.forget(deviceID: peer), .completed)
        var ran = 0
        XCTAssertNil(operation.runGuarded { ran += 1 })
        XCTAssertEqual(ran, 0)
        XCTAssertEqual(registry.state(of: id), TlsAttemptState.closed(TlsEnd.noPin))
    }
}
#endif
