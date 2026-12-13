#if DEBUG   // uses the DEBUG-only test seam of the registry; compiled out of release test runs
import CryptoKit
import Foundation
import TelunTlsAuth
import XCTest
@testable import BridgeyMac

/// C2.2 (M2-M4) over the REAL MacTrustRegistry (fake Keychain), the real Forget (`MacTrustRegistry.forget`) and the real pin paths (`replacePin`, `remember`). The registry is
/// confined to the main thread (as MacTrustRegistry is), so interleavings are placed deterministically: between the commit and the publication (`transaction` hook), inside
/// a sink callback, or between two calls. The channel fake has the semantics of the real SecureChannel (a close before the handler is installed is replayed exactly once);
/// the real channel is tested in TelunTlsAuthTests.
final class TlsConnectionRegistryHardeningTests: XCTestCase {
    private let low = "00000000-0000-4000-8000-000000000001"
    private let peer = "abcdefab-1111-4aaa-8bbb-cccccccccccc"
    private let ownKey = Data(repeating: 5, count: 65)
    private let keyA = P256.Signing.PrivateKey().publicKey.x963Representation
    private let keyB = P256.Signing.PrivateKey().publicKey.x963Representation

    private final class Revocations: RevocationStoring {
        var state: RevocationState = .empty
        func read() -> RevocationState { state }
        func begin(_ id: String) -> Bool { state = .ids(state.pendingIDs.union([id])); return true }
        func complete(_ id: String) -> Bool {
            let rest = state.pendingIDs.filter { !MacTrustRegistry.sameDevice($0, id) }
            state = rest.isEmpty ? .empty : .ids(Set(rest)); return true
        }
    }
    private final class Channel: TlsAuthenticatedChannel {
        let peerDeviceID: String, peerIdentityKey: Data
        var connectionID = Data()
        private(set) var closes = 0, sent = 0
        var onInstall: (() -> Void)?
        private var closedHandler: (() -> Void)?
        private var peerHasClosed = false, closeDelivered = false
        init(peer: String, key: Data) { peerDeviceID = peer; peerIdentityKey = key }
        func send(_ payload: Data) { sent += 1 }
        func setReceiver(_ handler: @escaping (Data) -> Void) {}
        func onClosed(_ handler: @escaping () -> Void) { closedHandler = handler; onInstall?(); deliver() }
        func close() { closes += 1 }
        func peerClosed() { peerHasClosed = true; deliver() }
        private func deliver() { if peerHasClosed, !closeDelivered, let h = closedHandler { closeDelivered = true; h() } }
    }
    private final class Sink: TlsSessionSink {
        private(set) var log: [(UInt64Box, String)] = []
        struct UInt64Box: Hashable { let id: TlsAttemptID }
        var onRegistered: ((TlsSession) -> Void)?
        func sessionRegistered(_ session: TlsSession) { log.append((.init(id: session.id), "R")); onRegistered?(session) }
        func sessionEnded(_ session: TlsSession, reason: TlsEnd) { log.append((.init(id: session.id), "E:\(reason)")) }
        func events(of id: TlsAttemptID) -> [String] { log.filter { $0.0.id == id }.map(\.1) }
        var all: [String] { log.map(\.1) }
    }

    private var identity: Data? = nil
    private var lifecycle: TlsIdentityLifecycle!
    private var trust: MacTrustRegistry!
    private var revocations = Revocations()
    private var sink = Sink()
    private var registry: TlsConnectionRegistry!
    private var afterCommit: (() -> Void)?

    override func setUp() {
        identity = ownKey
        lifecycle = TlsIdentityLifecycle(read: { [unowned self] in identity.map(IdentityRead.present) ?? .absent }, store: nil)
        revocations = Revocations(); sink = Sink(); afterCommit = nil
        trust = MacTrustRegistry(service: "dev.bridgey.tests.tlshardening", migrating: [], revocations: revocations, keychain: FakeKeychain())
        XCTAssertEqual(pin(keyA), .created(deviceID: peer))
        registry = TlsConnectionRegistry(
            environment: .init(localDeviceID: low, pins: TlsPinDirectory(trust: trust), revocations: TlsRevocationView(trust: trust),
                               identity: lifecycle, trustGeneration: { [unowned self] in trust.trustGeneration(of: $0) }),
            transaction: { [unowned self] body in body(); afterCommit?() })
        registry.sink = sink
    }

    @discardableResult
    private func pin(_ key: Data, expected: PinExpectation = .absent) -> PinWriteResult {
        trust.replacePin(deviceID: peer, expected: expected, identityKey: key.base64EncodedString(), name: "Phone", verifiedPlatform: "android", at: Date())
    }
    private func attempt(locally: Bool = false) -> TlsAttemptID {
        let id = registry.beginAttempt(initiatedLocally: locally, expectedPeer: nil, identityKey: ownKey) { _ in }
        XCTAssertTrue(registry.markAuthenticating(id))
        return id
    }
    private func session(key: Data? = nil, locally: Bool = false) throws -> (TlsSession, Channel, TlsAttemptID) {
        let id = attempt(locally: locally); let channel = Channel(peer: peer, key: key ?? keyA)
        return (try XCTUnwrap(registry.registerForTesting(id, channel: channel)), channel, id)
    }

    // MARK: M2 trust generation, through the real production paths of trust change

    func testAPinReplacedByAnotherKeyRejectsTheOldSession() throws {
        let (session, channel, id) = try session()
        XCTAssertEqual(pin(keyB, expected: .key(keyA.base64EncodedString())), .replaced(deviceID: peer))   // the QR replacement path
        XCTAssertFalse(session.send(Data([1])))
        XCTAssertEqual(channel.sent, 0); XCTAssertEqual(channel.closes, 1)
        XCTAssertEqual(registry.state(of: id), .closed(.trustChanged))
    }

    func testAToBToAKeepsTheOldSessionRejected() throws {
        let (session, _, _) = try session()
        pin(keyB, expected: .key(keyA.base64EncodedString()))
        pin(keyA, expected: .key(keyB.base64EncodedString()))     // the same pin as when the session was registered; nobody used the session in between
        XCTAssertFalse(session.isUsable, "the generation moved twice, the equal pin proves nothing")
    }

    func testForgetAndThePairingOfTheSameKeyDoNotReviveTheOldSessionEvenWithoutAnyHook() throws {
        let (session, channel, _) = try session()
        XCTAssertEqual(trust.forget(deviceID: peer), .completed)   // no abort: the hook did not run
        XCTAssertEqual(pin(keyA), .created(deviceID: peer))        // the same key again
        XCTAssertFalse(session.isUsable)
        XCTAssertFalse(session.send(Data([1])))
        XCTAssertEqual(channel.sent, 0)
    }

    func testRememberAfterForgetWithTheSameKeyDoesNotReviveEither() throws {
        let (session, _, _) = try session()
        XCTAssertEqual(trust.forget(deviceID: peer), .completed)
        XCTAssertTrue(trust.remember(deviceID: peer, name: "Phone", identityKey: keyA.base64EncodedString()))
        XCTAssertFalse(session.isUsable)
    }

    func testARefreshWithTheSameKeyAndMetadataKeepTheSessionValid() throws {
        let (session, _, _) = try session()
        XCTAssertEqual(pin(keyA, expected: .key(keyA.base64EncodedString())), .refreshed(deviceID: peer))
        XCTAssertTrue(trust.remember(deviceID: peer, name: "Renamed", identityKey: keyA.base64EncodedString()))
        XCTAssertTrue(trust.updateMetadata(deviceID: peer, name: "Renamed", platform: "android", deviceType: "phone", protocolVersion: 1, lastSeen: Date()))
        XCTAssertTrue(session.isUsable, "a connection's bookkeeping must not end its session")
    }

    func testAReloadInvalidatesEveryGeneration() throws {
        let (session, _, _) = try session()
        XCTAssertTrue(trust.retryLoad())
        XCTAssertFalse(session.isUsable)
    }

    func testAnIdentityChangeEndsTheSessionAtTheGate() throws {
        let (session, _, id) = try session()
        let changed = Data(repeating: 6, count: 65)
        identity = changed
        _ = lifecycle.rotate(abortSessions: {}, replace: { .present(changed) })
        XCTAssertFalse(session.isUsable)
        XCTAssertEqual(registry.state(of: id), .closed(.identityChanged))
    }

    func testRepeatedInvalidationIsIdempotent() throws {
        let (session, channel, id) = try session()
        pin(keyB, expected: .key(keyA.base64EncodedString()))
        for _ in 0..<3 { _ = session.isUsable; registry.abort(peer: peer); registry.abortAll(); registry.close(id) }
        XCTAssertEqual(channel.closes, 1)
        XCTAssertEqual(sink.events(of: id), ["R", "E:trustChanged"])
    }

    func testAPinChangeBetweenTheGenerationAndThePinReadInvalidatesTheNewSession() throws {
        // The generation is read before the pin. If the pin changes right after, the session is registered with the OLD generation and ends at its first use.
        var changed = false
        afterCommit = { [unowned self] in if !changed { changed = true; pin(keyB, expected: .key(keyA.base64EncodedString())) } }
        let id = attempt(); let channel = Channel(peer: peer, key: keyA)
        let session = try XCTUnwrap(registry.registerForTesting(id, channel: channel))
        XCTAssertFalse(session.isUsable)
    }

    // MARK: M3 a close is never lost

    func testACloseBeforeTheHandlerIsInstalledEndsTheSessionAndFreesTheSlot() throws {
        let id = attempt(); let channel = Channel(peer: peer, key: keyA)
        channel.peerClosed()
        let session = try XCTUnwrap(registry.registerForTesting(id, channel: channel))
        XCTAssertFalse(session.isUsable)
        XCTAssertEqual(registry.state(of: id), .closed(.peerClosed))
        XCTAssertTrue(sink.all.isEmpty, "a session that was dead before it was published is never shown as active")
        _ = try session2(locally: true)                            // the slot is free
    }

    private func session2(locally: Bool) throws -> TlsSession { try session(locally: locally).0 }

    func testACloseDuringTheInstallationIsDeliveredOnce() throws {
        let id = attempt(); let channel = Channel(peer: peer, key: keyA)
        channel.onInstall = { channel.peerClosed() }
        let session = try XCTUnwrap(registry.registerForTesting(id, channel: channel))
        XCTAssertFalse(session.isUsable)
        XCTAssertEqual(registry.state(of: id), .closed(.peerClosed))
        XCTAssertEqual(channel.closes, 1)
    }

    func testACloseRightAfterTheInstallationAndRepeatedClosesEndItOnce() throws {
        let (session, channel, id) = try session()
        channel.peerClosed(); channel.peerClosed(); session.close(); registry.close(id)
        XCTAssertEqual(sink.events(of: id), ["R", "E:peerClosed"])
        XCTAssertEqual(channel.closes, 1)
    }

    // MARK: M4 ordered events

    func testAnAbortBetweenTheCommitAndThePublicationShowsTheSinkNothing() throws {
        afterCommit = { [unowned self] in registry.abort(peer: peer) }
        let id = attempt(); let channel = Channel(peer: peer, key: keyA)
        let session = try XCTUnwrap(registry.registerForTesting(id, channel: channel))
        XCTAssertFalse(session.isUsable)
        XCTAssertEqual(registry.state(of: id), .closed(.aborted))
        XCTAssertTrue(sink.all.isEmpty, "neither event reaches the sink")
        XCTAssertEqual(channel.closes, 1)
    }

    func testAFinishBetweenTheCommitAndThePublicationShowsTheSinkNothing() throws {
        let id = attempt()
        afterCommit = { [unowned self] in registry.close(id) }
        _ = registry.registerForTesting(id, channel: Channel(peer: peer, key: keyA))
        XCTAssertTrue(sink.all.isEmpty)
    }

    func testTheLoserEndsInTheStepTheWinnerCommitsAndIsNeverShownAfterIt() throws {
        let (loser, _, loserID) = try session(locally: false)       // the non-preferred initiator registered first
        var loserUsableWhenWinnerWasShown: Bool?
        sink.onRegistered = { s in if s.id != loserID { loserUsableWhenWinnerWasShown = loser.isUsable } }
        let (winner, _, winnerID) = try session(locally: true)      // `low` is local, so the locally initiated one wins
        XCTAssertTrue(winner.isUsable); XCTAssertFalse(loser.isUsable)
        XCTAssertEqual(loserUsableWhenWinnerWasShown, false)
        XCTAssertEqual(sink.events(of: loserID), ["R", "E:superseded"])
        XCTAssertEqual(sink.events(of: winnerID), ["R"])
        XCTAssertEqual(sink.all, ["R", "E:superseded", "R"], "the loser is ended before the winner is registered")
    }

    func testASinkThatReEntersTheRegistryStillSeesRegisteredBeforeEnded() throws {
        sink.onRegistered = { [unowned self] _ in registry.abort(peer: peer) }
        let (_, _, id) = try session()
        XCTAssertEqual(sink.events(of: id), ["R", "E:aborted"])
    }

    func testAForgetThatStartsWhileTheSinkIsBeingToldLeavesNothingUsable() throws {
        sink.onRegistered = { [unowned self] _ in
            XCTAssertEqual(trust.forget(deviceID: peer), .completed)
            registry.abort(peer: peer)
        }
        let (session, channel, id) = try session()
        XCTAssertFalse(session.isUsable)
        XCTAssertNil(trust.identityKey(for: peer))
        XCTAssertEqual(channel.closes, 1)
        XCTAssertEqual(sink.events(of: id), ["R", "E:aborted"])
    }

    // MARK: integration

    func testManyAttemptsOfTheSamePeerLeaveExactlyOneSession() throws {
        let attempts = (0..<6).map { (attempt(locally: $0 % 2 == 0), Channel(peer: peer, key: keyA)) }
        for (id, channel) in attempts { _ = registry.registerForTesting(id, channel: channel) }
        XCTAssertEqual(attempts.filter { registry.state(of: $0.0) == .authenticated }.count, 1)
        XCTAssertTrue(attempts.allSatisfy { (id, c) in (registry.state(of: id) == .authenticated) == (c.closes == 0) && c.closes <= 1 })
    }

    func testAnEndAndAReconnectLeaveARegistryTrustStoreAndSinkThatAgree() throws {
        let (first, firstChannel, firstID) = try session()
        first.close()                                              // the old connection ends...
        let (second, _, secondID) = try session(locally: true)    // ...and the peer reconnects
        XCTAssertTrue(second.isUsable)
        XCTAssertEqual(sink.all, ["R", "E:localClose", "R"])
        XCTAssertEqual(sink.events(of: firstID), ["R", "E:localClose"]); XCTAssertEqual(sink.events(of: secondID), ["R"])
        XCTAssertEqual(firstChannel.closes, 1)
        XCTAssertEqual(trust.identityKey(for: peer), keyA.base64EncodedString())
    }
}
#endif
