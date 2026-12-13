#if DEBUG   // uses the DEBUG-only test seam of the registry; compiled out of release test runs
import CryptoKit
import Foundation
import TelunTlsAuth
import XCTest
@testable import BridgeyMac

/// C2.3 on macOS: L2 (the dispatch boundary: a received message becomes an application operation only while the trust behind the session holds, and a guarded action is one
/// step with Forget) and L3 (no way into the registry except a finished tls.auth). L4 (the revocation ledger) is Android only: the macOS record already treats an unreadable
/// state as pending (TlsAdaptersTests). The registry and MacTrustRegistry are confined to the main thread, so Forget and a guarded action are one main-thread turn each; the
/// interleavings are placed deterministically (inside a handler, inside a guarded action, before the guarded action through the transaction hook).
final class TlsAuthorizationBoundaryTests: XCTestCase {
    private let low = "00000000-0000-4000-8000-000000000001"
    private let peer = "abcdefab-1111-4aaa-8bbb-cccccccccccc"
    private let ownKey = Data(repeating: 5, count: 65)
    private let keyA = P256.Signing.PrivateKey().publicKey.x963Representation

    /// The semantics of the real SecureChannel: bytes that arrive before a receiver is installed are queued and flushed, in order, when it is.
    private final class Channel: TlsAuthenticatedChannel {
        let peerDeviceID: String, peerIdentityKey: Data
        var connectionID = Data()
        private(set) var closes = 0
        private var receiver: ((Data) -> Void)?
        private var queued: [Data] = []
        init(peer: String, key: Data) { peerDeviceID = peer; peerIdentityKey = key }
        func send(_ payload: Data) {}
        func setReceiver(_ handler: @escaping (Data) -> Void) { receiver = handler; while !queued.isEmpty { handler(queued.removeFirst()) } }
        func onClosed(_ handler: @escaping () -> Void) {}
        func close() { closes += 1 }
        func receive(_ bytes: Data) { if let receiver { receiver(bytes) } else { queued.append(bytes) } }
    }
    private final class Revocations: RevocationStoring {
        var state: RevocationState = .empty
        func read() -> RevocationState { state }
        func begin(_ id: String) -> Bool { state = .ids(state.pendingIDs.union([id])); return true }
        func complete(_ id: String) -> Bool { state = .empty; return true }
    }

    private var trust: MacTrustRegistry!
    private var registry: TlsConnectionRegistry!
    private var beforeGuarded: (() -> Void)?
    private var revocations = Revocations()

    override func setUp() {
        beforeGuarded = nil; revocations = Revocations()
        trust = MacTrustRegistry(service: "dev.bridgey.tests.tlsboundary", migrating: [], revocations: revocations, keychain: FakeKeychain())
        XCTAssertEqual(trust.replacePin(deviceID: peer, expected: .absent, identityKey: keyA.base64EncodedString(), name: "Phone", verifiedPlatform: "android", at: Date()), .created(deviceID: peer))
        registry = TlsConnectionRegistry(
            environment: .init(localDeviceID: low, pins: TlsPinDirectory(trust: trust), revocations: TlsRevocationView(trust: trust),
                               identity: TlsIdentityLifecycle(read: { [ownKey] in .present(ownKey) }, store: nil), trustGeneration: { [unowned self] in trust.trustGeneration(of: $0) }),
            transaction: { [unowned self] body in beforeGuarded?(); body() })
    }

    private func session() throws -> (TlsSession, Channel) {
        let id = registry.beginAttempt(initiatedLocally: false, expectedPeer: nil, identityKey: ownKey) { _ in }
        XCTAssertTrue(registry.markAuthenticating(id))
        let channel = Channel(peer: peer, key: keyA)
        return (try XCTUnwrap(registry.registerForTesting(id, channel: channel)), channel)
    }

    private func forget() {
        XCTAssertEqual(trust.forget(deviceID: peer), .completed)
        registry.abort(peer: peer)                                  // what Effects.endSession does
    }

    // MARK: L2

    func testDataThatWaitedInTheQueueIsAuthorizedWhenItIsDispatchedNotWhenItArrived() throws {
        let (session, channel) = try session()
        channel.receive(Data([1])); channel.receive(Data([2]))      // received while the peer was trusted, no handler yet
        forget()
        var delivered = 0
        session.setReceiver { _, _ in delivered += 1 }               // dispatch happens now, after Forget
        XCTAssertEqual(delivered, 0)
    }

    func testDataReceivedAfterForgetNeverReachesTheHandler() throws {
        let (session, channel) = try session()
        var delivered = 0
        session.setReceiver { _, _ in delivered += 1 }
        channel.receive(Data([1]))
        forget()
        for _ in 0..<100 { channel.receive(Data([2])) }
        XCTAssertEqual(delivered, 1, "only the message received before Forget")
    }

    // R2: when the gate cannot answer in time (the main thread is busy), the block it could not dispatch must not vanish while the session looks usable.
    func testABlockThatTheGateCouldNotDispatchInTimeEndsTheSessionInsteadOfBeingDroppedSilently() throws {
        let (session, channel) = try session()
        var delivered = 0
        session.setReceiver { _, _ in delivered += 1 }
        let saved = MainThreadConfinement.readTimeout; MainThreadConfinement.readTimeout = 0.05; defer { MainThreadConfinement.readTimeout = saved }
        let received = DispatchSemaphore(value: 0)
        Thread.detachNewThread { channel.receive(Data([1])); received.signal() }      // the stream queue delivers while the main thread is busy (this test blocks it)
        received.wait()
        XCTAssertEqual(delivered, 0, "the timed-out block was not delivered")
        let closed = expectation(description: "the session is ended on the main thread")
        DispatchQueue.main.async { closed.fulfill() }                                  // runs after the queued close
        wait(for: [closed], timeout: 10)
        XCTAssertEqual(channel.closes, 1, "the stream is no longer intact: the session is closed, not left usable")
        XCTAssertFalse(session.isUsable)
    }

    func testAnOperationThatTimesOutIsReportedAsTimedOutNotAsRefused() throws {
        let (session, _) = try session()
        let saved = MainThreadConfinement.readTimeout; MainThreadConfinement.readTimeout = 0.05; defer { MainThreadConfinement.readTimeout = saved }
        let result = DispatchSemaphore(value: 0); var entry: String?
        Thread.detachNewThread { if case .timedOut = self.registry.enter(session.id) { entry = "timedOut" } else { entry = "other" }; result.signal() }
        result.wait()
        XCTAssertEqual(entry, "timedOut")
        XCTAssertTrue(session.isUsable, "a timeout decided nothing: the session was not ended by the gate itself")
        if case .entered = registry.enter(session.id) {} else { XCTFail("on the main thread the gate answers") }
    }

    func testTheDispatchGateAloneRefusesDataAfterAForgetWhoseHookNeverRan() throws {
        let (session, channel) = try session()
        var delivered = 0
        session.setReceiver { _, _ in delivered += 1 }
        XCTAssertEqual(trust.forget(deviceID: peer), .completed)     // no abort: the registry still holds the session
        channel.receive(Data([1]))
        XCTAssertEqual(delivered, 0)
        XCTAssertEqual(channel.closes, 1)
    }

    func testAForgetInsideTheHandlerStopsTheQueuedMessagesBehindIt() throws {
        let (session, channel) = try session()
        for i in 0..<5 { channel.receive(Data([UInt8(i)])) }         // five messages queued before any handler
        var seen: [UInt8] = []
        session.setReceiver { [unowned self] bytes, _ in seen.append(bytes[0]); if bytes[0] == 1 { forget() } }
        XCTAssertEqual(seen, [0, 1], "messages 0 and 1 were dispatched, 2...4 were not")
    }

    func testAHandlerThatAlreadyStartedFinishesAndItsLaterGuardedActionsDoNotRun() throws {
        let (session, channel) = try session()
        var authorizedAfter: Bool?, guardedRuns = 0, finished = 0
        session.setReceiver { [unowned self] _, op in
            forget()                                                  // Forget completes while the handler runs
            authorizedAfter = op.isAuthorized
            XCTAssertNil(op.runGuarded { guardedRuns += 1 })
            finished += 1                                             // the unguarded rest of an operation that started is not cancelled
        }
        channel.receive(Data([1]))
        XCTAssertEqual(authorizedAfter, false); XCTAssertEqual(guardedRuns, 0)
        XCTAssertEqual(finished, 1, "an operation that started runs to its end (documented)")
    }

    func testAStaleOperationIsNeverReactivatedEvenByPairingTheSameKeyAgain() throws {
        let (session, channel) = try session()
        var op: TlsOperation?
        session.setReceiver { _, o in op = o }
        channel.receive(Data([1]))
        let stale = try XCTUnwrap(op)
        XCTAssertTrue(stale.isAuthorized)
        forget()
        XCTAssertEqual(trust.replacePin(deviceID: peer, expected: .absent, identityKey: keyA.base64EncodedString(), name: "Phone", verifiedPlatform: "android", at: Date()), .created(deviceID: peer))
        for _ in 0..<3 { XCTAssertFalse(stale.isAuthorized); XCTAssertNil(stale.runGuarded { 1 }) }
    }

    func testAGuardedActionAndForgetAreOneStepRelativeToEachOther() throws {
        // (a) Forget happens right before the check of the action (the transaction hook): the action does not run.
        do {
            let (session, channel) = try session()
            var op: TlsOperation?
            session.setReceiver { _, o in op = o }; channel.receive(Data([1]))
            beforeGuarded = { [unowned self] in beforeGuarded = nil; forget() }
            var ran = 0
            XCTAssertNil(op?.runGuarded { ran += 1 })
            XCTAssertEqual(ran, 0, "the action never ran for a forgotten peer")
        }
        // (b) The action is running when Forget is requested from inside it: Forget does its work after the action's step and the action's effect comes first.
        setUp()
        do {
            let (session, channel) = try session()
            var op: TlsOperation?
            session.setReceiver { _, o in op = o }; channel.receive(Data([1]))
            var order: [String] = []
            XCTAssertNotNil(op?.runGuarded { () -> Bool in order.append("action"); self.forget(); order.append("forget returned"); return true })
            XCTAssertEqual(order, ["action", "forget returned"])
            XCTAssertNil(op?.runGuarded { () -> Bool in order.append("late"); return true })
            XCTAssertEqual(order, ["action", "forget returned"])
        }
    }

    func testNoNewSideEffectAfterForgetHasCompleted() throws {
        let (session, channel) = try session()
        var effects = 0
        session.setReceiver { _, op in op.runGuarded { effects += 1 } }
        channel.receive(Data([1]))
        XCTAssertEqual(effects, 1)
        forget()
        for _ in 0..<100 { channel.receive(Data([2])) }
        XCTAssertEqual(effects, 1)
    }

    // MARK: L3

    private var productionSources: [URL] {
        var url = URL(fileURLWithPath: #filePath)
        while url.lastPathComponent != "macos" && url.path != "/" { url.deleteLastPathComponent() }
        let dir = url.appendingPathComponent("Sources/BridgeyMac")
        return (FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []).filter { $0.pathExtension == "swift" }
    }

    func testOnlyTheCoreChannelConformsToTheChannelProtocolInProduction() throws {
        XCTAssertFalse(productionSources.isEmpty)
        var conformances: [String] = []
        for file in productionSources {
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") where line.contains("TlsAuthenticatedChannel") && (line.contains("extension ") || line.contains("class ") || line.contains("struct ")) {
                conformances.append("\(file.lastPathComponent): \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        XCTAssertEqual(conformances.count, 1, "\(conformances)")
        XCTAssertTrue(conformances[0].contains("extension ClaimedChannel: TlsAuthenticatedChannel"), "\(conformances)")
    }

    func testNoProductionSourceUsesTheRegistryTestEntry() throws {
        for file in productionSources where file.lastPathComponent != "TlsConnectionRegistry.swift" {
            XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("registerForTesting"), file.lastPathComponent)
        }
        let registrySource = try String(contentsOf: productionSources.first { $0.lastPathComponent == "TlsConnectionRegistry.swift" }!, encoding: .utf8)
        let entry = try XCTUnwrap(registrySource.range(of: "func registerForTesting"))
        XCTAssertTrue(registrySource[..<entry.lowerBound].components(separatedBy: "\n#if DEBUG").count > 1, "the test entry is inside #if DEBUG: a release build does not contain it")
    }

    func testAFailedOrSilentOutcomeEndsTheAttemptAndPublishesNothing() {
        let a = registry.beginAttempt(initiatedLocally: false, expectedPeer: nil, identityKey: ownKey) { _ in }
        XCTAssertTrue(registry.markAuthenticating(a))
        registry.completion(for: a)(.closedSilently(.timeout))
        XCTAssertEqual(registry.state(of: a), .rejected(.authenticationFailed))
        let b = registry.beginAttempt(initiatedLocally: false, expectedPeer: nil, identityKey: ownKey) { _ in }
        XCTAssertNil(registry.complete(b, outcome: .closedSilently(.peerClosed)))
        XCTAssertEqual(registry.state(of: b), .rejected(.authenticationFailed))
    }

    // MARK: parity with the Android ledger (L4): an unreadable revocation record is pending, everything is blocked

    func testAnUnreadableRevocationRecordBlocksRegistrationAndTheGate() throws {
        let (session, _) = try session()
        revocations.state = .unreadable
        XCTAssertTrue(TlsRevocationView(trust: trust).isRevocationPending(peer))
        let id = registry.beginAttempt(initiatedLocally: false, expectedPeer: nil, identityKey: ownKey) { _ in }
        XCTAssertNil(registry.registerForTesting(id, channel: Channel(peer: peer, key: keyA)))
        XCTAssertEqual(registry.state(of: id), .rejected(.revoked))
        XCTAssertTrue(session.isUsable, "the live session still has its pin; the registration is what the unreadable record blocks")
    }
}
#endif
