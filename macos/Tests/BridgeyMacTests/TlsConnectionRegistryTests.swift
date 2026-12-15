#if DEBUG   // uses the DEBUG-only test seam of the registry; compiled out of release test runs
import CryptoKit
import Foundation
import TelunTlsAuth
import XCTest
@testable import BridgeyMac

/// S1-S5 of the TLS connection lifecycle. Interleavings are made deterministic by placing the competing action at an exact point: before the registration transaction
/// (`transaction` hook), inside a trust read (a port that performs the Forget when it is read) or between two registry calls. Nothing sleeps.
final class TlsConnectionRegistryTests: XCTestCase {
    private let low = "00000000-0000-4000-8000-000000000001"      // the lower deviceId: the preferred initiator
    private let high = "00000000-0000-4000-8000-000000000002"
    private let keyHigh = Data(repeating: 7, count: 65)
    private let keyLow = Data(repeating: 9, count: 65)
    private let ownKey = Data(repeating: 5, count: 65)

    private final class Pins: PinDirectory {
        var peers: [String: PinnedPeer] = [:]
        func pinnedPeer(deviceID: String) -> PinnedPeer? { peers[deviceID] }
    }
    private final class Revocations: RevocationView {
        var pending: Set<String> = []
        var onRead: (() -> Void)?
        func isRevocationPending(_ deviceID: String) -> Bool { onRead?(); return pending.contains(deviceID) }
    }
    private final class Channel: TlsAuthenticatedChannel {
        let peerDeviceID: String, peerIdentityKey: Data
        var connectionID = Data()
        private(set) var sent: [Data] = []
        private(set) var closes = 0
        var onSend: (() -> Void)?
        private var receiver: ((Data) -> Void)?
        // The semantics of the real SecureChannel since C2.2: a close that happened before the handler was installed is replayed, exactly once.
        private var closedHandler: (() -> Void)?
        private var peerHasClosed = false, closeDelivered = false
        init(peer: String, key: Data) { peerDeviceID = peer; peerIdentityKey = key }
        func send(_ payload: Data) { sent.append(payload); onSend?() }
        func setReceiver(_ handler: @escaping (Data) -> Void) { receiver = handler }
        func onClosed(_ handler: @escaping () -> Void) { closedHandler = handler; deliverClose() }
        private func deliverClose() { if peerHasClosed, !closeDelivered, let h = closedHandler { closeDelivered = true; h() } }
        func close() { closes += 1 }
        func receive(_ bytes: Data) { receiver?(bytes) }
        func peerClosed() { peerHasClosed = true; deliverClose() }
    }
    private final class Sink: TlsSessionSink {
        var registered: [TlsAttemptID] = [], ended: [(TlsAttemptID, TlsEnd)] = []
        func sessionRegistered(_ session: TlsSession) { registered.append(session.id) }
        func sessionEnded(_ session: TlsSession, reason: TlsEnd) { ended.append((session.id, reason)) }
    }

    private var identity: Data? = nil
    private var lifecycle: TlsIdentityLifecycle!
    private var generation: UInt64 = 1
    private var keep: TlsConnectionRegistry?   // a session holds its registry weakly: without an owner it is unusable (fail closed)
    private var cancels: [(String?)] = []

    private var sinks: [Sink] = []

    private func makeRegistry(local: String, pins: PinDirectory, revocations: RevocationView, sink: Sink, generation custom: ((String) -> UInt64)? = nil,
                              transaction: @escaping (() -> Void) -> Void = { $0() }) -> TlsConnectionRegistry {
        identity = ownKey
        lifecycle = TlsIdentityLifecycle(read: { [unowned self] in identity.map(IdentityRead.present) ?? .absent }, store: nil)
        generation = 1
        let registry = TlsConnectionRegistry(
            environment: .init(localDeviceID: local, pins: pins, revocations: revocations, identity: lifecycle,
                               trustGeneration: { [unowned self] id in custom?(id) ?? generation }),
            transaction: transaction)
        registry.sink = sink   // weak in the registry: the test keeps it
        sinks.append(sink)
        return registry
    }

    /// Reset Identity without ending sessions: the lifecycle commits a NEW key (the way the application changes it), nothing is aborted.
    private func changeIdentity(to key: Data) {
        identity = key
        _ = lifecycle.rotate(abortSessions: {}, replace: { .present(key) })
    }

    private func begin(_ registry: TlsConnectionRegistry, locally: Bool, expected: String? = nil, key: Data? = nil) -> TlsAttemptID {
        let id = registry.beginAttempt(initiatedLocally: locally, expectedPeer: expected, identityKey: key ?? ownKey) { [unowned self] in cancels.append($0) }
        XCTAssertTrue(registry.markAuthenticating(id))
        return id
    }

    private func pinned(_ pins: Pins, _ peer: String, _ key: Data) { pins.peers[peer] = PinnedPeer(deviceID: peer, identityKey: key) }

    // MARK: S1 forget versus registration

    func testARegistrationWhoseTrustHoldsBecomesUsable() throws {
        let pins = Pins(), sink = Sink()
        pinned(pins, high, keyHigh)
        let registry = makeRegistry(local: low, pins: pins, revocations: Revocations(), sink: sink)
        let id = begin(registry, locally: true, expected: high)
        let channel = Channel(peer: high, key: keyHigh)
        let session = try XCTUnwrap(registry.registerForTesting(id, channel: channel))
        XCTAssertEqual(registry.state(of: id), .authenticated)
        XCTAssertTrue(session.send(Data([1])))
        XCTAssertEqual(channel.sent, [Data([1])])
        XCTAssertEqual(sink.registered, [id])
    }

    func testForgetBeforeRegistrationRejectsAndClosesTheChannelOnce() {
        let pins = Pins(), sink = Sink()
        pinned(pins, high, keyHigh)
        let registry = makeRegistry(local: low, pins: pins, revocations: Revocations(), sink: sink)
        let id = begin(registry, locally: false)
        pins.peers[high] = nil                                   // the authentication succeeded, then the user forgot the peer
        let channel = Channel(peer: high, key: keyHigh)
        XCTAssertNil(registry.registerForTesting(id, channel: channel))
        XCTAssertEqual(registry.state(of: id), .rejected(.noPin))
        XCTAssertEqual(channel.closes, 1)
        XCTAssertTrue(sink.registered.isEmpty, "nothing was published")
    }

    func testForgetThatStartsWhileRegistrationIsWaitingRejectsIt() {
        let pins = Pins(), sink = Sink()
        pinned(pins, high, keyHigh)
        // The registration waits for the transaction (on Android: TrustTransactions.underLock); a Forget runs first.
        let registry = makeRegistry(local: low, pins: pins, revocations: Revocations(), sink: sink, transaction: { body in pins.peers[self.high] = nil; body() })
        let id = begin(registry, locally: false)
        let channel = Channel(peer: high, key: keyHigh)
        XCTAssertNil(registry.registerForTesting(id, channel: channel))
        XCTAssertEqual(channel.closes, 1)
        XCTAssertTrue(sink.registered.isEmpty)
    }

    func testAPendingRevocationRejectsTheRegistration() {
        let pins = Pins(), revocations = Revocations()
        pinned(pins, high, keyHigh); revocations.pending = [high]
        let registry = makeRegistry(local: low, pins: pins, revocations: revocations, sink: Sink())
        let id = begin(registry, locally: false)
        let channel = Channel(peer: high, key: keyHigh)
        XCTAssertNil(registry.registerForTesting(id, channel: channel))
        XCTAssertEqual(registry.state(of: id), .rejected(.revoked))
        XCTAssertEqual(channel.closes, 1)
    }

    /// The Forget happens INSIDE the validation (the revocation read triggers it). Because the pin is read last, the registration still sees it.
    func testAForgetDuringValidationIsSeenByTheLastRead() {
        let pins = Pins(), revocations = Revocations()
        pinned(pins, high, keyHigh)
        revocations.onRead = { pins.peers[self.high] = nil }
        let registry = makeRegistry(local: low, pins: pins, revocations: revocations, sink: Sink())
        let id = begin(registry, locally: false)
        XCTAssertNil(registry.registerForTesting(id, channel: Channel(peer: high, key: keyHigh)))
        XCTAssertEqual(registry.state(of: id), .rejected(.noPin))
    }

    func testAChangedPinRejectsTheRegistration() {
        let pins = Pins()
        pinned(pins, high, Data(repeating: 1, count: 65))
        let registry = makeRegistry(local: low, pins: pins, revocations: Revocations(), sink: Sink())
        let id = begin(registry, locally: false)
        XCTAssertNil(registry.registerForTesting(id, channel: Channel(peer: high, key: keyHigh)))
        XCTAssertEqual(registry.state(of: id), .rejected(.pinChanged))
    }

    func testTheChannelOfAnotherDeviceThanExpectedIsRejected() {
        let pins = Pins()
        pinned(pins, high, keyHigh)
        let registry = makeRegistry(local: low, pins: pins, revocations: Revocations(), sink: Sink())
        let id = begin(registry, locally: true, expected: "00000000-0000-4000-8000-000000000003")
        let channel = Channel(peer: high, key: keyHigh)
        XCTAssertNil(registry.registerForTesting(id, channel: channel))
        XCTAssertEqual(channel.closes, 1)
    }

    // MARK: S2 forget after registration, use gate

    private func registered() throws -> (TlsConnectionRegistry, TlsSession, Channel, Pins, Sink, TlsAttemptID) {
        let pins = Pins(), sink = Sink()
        pinned(pins, high, keyHigh)
        let registry = makeRegistry(local: low, pins: pins, revocations: Revocations(), sink: sink)
        keep = registry
        let id = begin(registry, locally: true, expected: high)
        let channel = Channel(peer: high, key: keyHigh)
        return (registry, try XCTUnwrap(registry.registerForTesting(id, channel: channel)), channel, pins, sink, id)
    }

    func testAbortClosesTheSessionAndNothingIsUsableAfterIt() throws {
        let (registry, session, channel, _, sink, id) = try registered()
        registry.abort(peer: high)
        XCTAssertFalse(session.isUsable)
        XCTAssertFalse(session.send(Data([1])))
        XCTAssertTrue(channel.sent.isEmpty)
        XCTAssertEqual(channel.closes, 1)
        XCTAssertEqual(registry.state(of: id), .closed(.aborted))
        XCTAssertEqual(sink.ended.map(\.1), [.aborted])
    }

    /// The gate alone is enough: even if no one calls abort, a session whose pin is gone is not usable and is closed by the failed use.
    func testTheGateStopsASessionWhoseTrustIsGoneWithoutAnyAbort() throws {
        let (_, session, channel, pins, sink, _) = try registered()
        pins.peers[high] = nil                                   // Forget removed the pin; its hook has not run (yet)
        XCTAssertFalse(session.send(Data([1])))
        XCTAssertTrue(channel.sent.isEmpty)
        XCTAssertEqual(channel.closes, 1)
        XCTAssertEqual(sink.ended.map(\.1), [.noPin])
    }

    func testIncomingBytesAreDroppedAfterTheTrustIsGone() throws {
        let (_, session, channel, pins, _, _) = try registered()
        var received: [Data] = []
        session.setReceiver { bytes, _ in received.append(bytes) }
        channel.receive(Data([1]))
        pins.peers[high] = nil
        channel.receive(Data([2]))
        XCTAssertEqual(received, [Data([1])], "bytes that arrive after the Forget are not delivered")
    }

    /// A send that already passed the gate completes; the Forget that starts during it takes effect for the NEXT operation.
    func testAnOperationAlreadyRunningCompletesAndNoNewOneStarts() throws {
        let (_, session, channel, pins, _, _) = try registered()
        channel.onSend = { pins.peers[self.high] = nil }         // the Forget happens while the first send is in progress
        XCTAssertTrue(session.send(Data([1])))
        XCTAssertFalse(session.send(Data([2])))
        XCTAssertEqual(channel.sent, [Data([1])])
    }

    func testAbortOfAnotherPeerLeavesTheSessionAlone() throws {
        let (registry, session, channel, _, _, _) = try registered()
        registry.abort(peer: "00000000-0000-4000-8000-000000000003")
        XCTAssertTrue(session.isUsable)
        XCTAssertEqual(channel.closes, 0)
    }

    func testAbortTellsARunningHandshakeWhosePeerIsNotKnownYet() {
        let registry = makeRegistry(local: low, pins: Pins(), revocations: Revocations(), sink: Sink())
        let id = begin(registry, locally: false)
        registry.abort(peer: high)
        XCTAssertEqual(cancels.compactMap { $0 }, [high], "the handshake is notified (HandshakeHandle.revocationChanged), not ended")
        XCTAssertEqual(registry.state(of: id), .authenticating)
    }

    func testAbortEndsARunningHandshakeOfThatPeer() {
        let registry = makeRegistry(local: low, pins: Pins(), revocations: Revocations(), sink: Sink())
        let id = begin(registry, locally: true, expected: high)
        registry.abort(peer: high)
        XCTAssertEqual(registry.state(of: id), .rejected(.aborted))
        XCTAssertTrue(cancels.contains { $0 == nil }, "the stream of the handshake is closed")
    }

    // MARK: S3 late callbacks, idempotence

    func testALateCompletionAfterAbortPublishesNothingAndClosesTheChannel() {
        let pins = Pins(), sink = Sink()
        pinned(pins, high, keyHigh)
        let registry = makeRegistry(local: low, pins: pins, revocations: Revocations(), sink: sink)
        let id = begin(registry, locally: true, expected: high)
        registry.abort(peer: high)
        let channel = Channel(peer: high, key: keyHigh)
        XCTAssertNil(registry.registerForTesting(id, channel: channel))
        XCTAssertEqual(channel.closes, 1)
        XCTAssertTrue(sink.registered.isEmpty)
        XCTAssertEqual(registry.state(of: id), .rejected(.aborted))
    }

    func testACallbackOfAnOlderAttemptNeverTouchesTheNewerOne() throws {
        let pins = Pins(), sink = Sink()
        pinned(pins, high, keyHigh)
        let registry = makeRegistry(local: low, pins: pins, revocations: Revocations(), sink: sink)
        let old = begin(registry, locally: true, expected: high)
        registry.attemptFailed(old, .transportFailed)
        let newer = begin(registry, locally: true, expected: high)
        let newChannel = Channel(peer: high, key: keyHigh)
        let session = try XCTUnwrap(registry.registerForTesting(newer, channel: newChannel))
        let lateChannel = Channel(peer: high, key: keyHigh)
        XCTAssertNil(registry.registerForTesting(old, channel: lateChannel))
        registry.attemptFailed(old, .authenticationFailed)
        registry.close(old)
        XCTAssertEqual(lateChannel.closes, 1)
        XCTAssertTrue(session.isUsable)
        XCTAssertEqual(newChannel.closes, 0)
        XCTAssertEqual(registry.state(of: newer), .authenticated)
    }

    func testADuplicateCompletionDoesNotReplaceOrCloseTheRegisteredSession() throws {
        let (registry, session, channel, _, sink, id) = try registered()
        let second = Channel(peer: high, key: keyHigh)
        XCTAssertNil(registry.registerForTesting(id, channel: second))
        XCTAssertEqual(second.closes, 1)
        XCTAssertEqual(channel.closes, 0)
        XCTAssertTrue(session.isUsable)
        XCTAssertEqual(sink.registered.count, 1)
    }

    func testCloseBeforeSuccessWinsAndCloseAfterSuccessEndsTheSessionOnce() throws {
        let pins = Pins(), sink = Sink()
        pinned(pins, high, keyHigh)
        let registry = makeRegistry(local: low, pins: pins, revocations: Revocations(), sink: sink)
        let first = begin(registry, locally: true, expected: high)
        registry.close(first)
        let lateChannel = Channel(peer: high, key: keyHigh)
        XCTAssertNil(registry.registerForTesting(first, channel: lateChannel))
        XCTAssertEqual(lateChannel.closes, 1)

        let second = begin(registry, locally: true, expected: high)
        let channel = Channel(peer: high, key: keyHigh)
        let session = try XCTUnwrap(registry.registerForTesting(second, channel: channel))
        session.close(); session.close(); registry.close(second); registry.abort(peer: high)
        channel.peerClosed()
        XCTAssertEqual(sink.ended.map(\.1), [.localClose], "ended exactly once")
        XCTAssertEqual(channel.closes, 1, "closed exactly once")
    }

    func testATerminalAttemptNeverBecomesActiveAgain() {
        let registry = makeRegistry(local: low, pins: Pins(), revocations: Revocations(), sink: Sink())
        let id = begin(registry, locally: true, expected: high)
        registry.attemptFailed(id, .transportFailed)
        XCTAssertFalse(registry.markAuthenticating(id))
        XCTAssertEqual(registry.state(of: id), .rejected(.transportFailed))
    }

    func testThePeerClosingEndsTheSessionOnce() throws {
        let (registry, session, channel, _, sink, id) = try registered()
        channel.peerClosed(); channel.peerClosed()
        XCTAssertFalse(session.isUsable)
        XCTAssertEqual(registry.state(of: id), .closed(.peerClosed))
        XCTAssertEqual(sink.ended.count, 1)
    }

    // MARK: S4 arbitration

    /// One table, shared with the Android test (ConnectionArbitrationTest): the same inputs, the same answers.
    static let arbitrationTable: [(local: String, remote: String, existing: ConnectionArbitration.Side, candidate: ConnectionArbitration.Side, replaces: Bool)] = [
        ("a", "b", .init(initiatedLocally: false, established: false), .init(initiatedLocally: true, established: false), true),    // V1: preferred (local a) dials, replaces a handshaking incoming
        ("a", "b", .init(initiatedLocally: true, established: false), .init(initiatedLocally: false, established: false), false),
        ("b", "a", .init(initiatedLocally: true, established: false), .init(initiatedLocally: false, established: false), true),    // the same pair seen from b
        ("b", "a", .init(initiatedLocally: false, established: false), .init(initiatedLocally: true, established: false), false),
        ("a", "b", .init(initiatedLocally: false, established: true), .init(initiatedLocally: true, established: false), false),    // V1: an established one always wins
        ("a", "b", .init(initiatedLocally: false, established: true), .init(initiatedLocally: true, established: true), true),      // TLS: both established, preferred wins
        ("a", "b", .init(initiatedLocally: true, established: true), .init(initiatedLocally: false, established: true), false),
        ("b", "a", .init(initiatedLocally: true, established: true), .init(initiatedLocally: false, established: true), true),
        ("b", "a", .init(initiatedLocally: false, established: true), .init(initiatedLocally: true, established: true), false),
        ("a", "b", .init(initiatedLocally: true, established: true), .init(initiatedLocally: true, established: true), false),      // same initiator twice: keep the existing one
        ("a", "b", .init(initiatedLocally: false, established: true), .init(initiatedLocally: false, established: true), false),
    ]

    func testTheSharedRuleAnswersTheTable() {
        for (index, row) in Self.arbitrationTable.enumerated() {
            XCTAssertEqual(ConnectionArbitration.candidateReplaces(localDeviceID: row.local, remoteDeviceID: row.remote, existing: row.existing, candidate: row.candidate),
                           row.replaces, "row \(index)")
        }
    }

    /// Both devices dial each other. X is initiated by `low` (the preferred initiator), Y by `high`. Each device sees X and Y complete in either order; both must keep X.
    func testBothDevicesConvergeOnTheSameConnectionInEveryOrder() throws {
        for (lowSeesXFirst, highSeesXFirst) in [(true, true), (true, false), (false, true), (false, false)] {
            // `low`: X is outgoing (initiated locally), Y incoming. `high`: X incoming, Y outgoing.
            let lowSide = try completeBoth(local: low, remote: high, remoteKey: keyHigh, localKey: keyLow, xInitiatedLocally: true, xFirst: lowSeesXFirst)
            let highSide = try completeBoth(local: high, remote: low, remoteKey: keyLow, localKey: keyHigh, xInitiatedLocally: false, xFirst: highSeesXFirst)
            XCTAssertEqual(lowSide, "X", "low keeps X (orders \(lowSeesXFirst), \(highSeesXFirst))")
            XCTAssertEqual(highSide, "X", "high keeps X (orders \(lowSeesXFirst), \(highSeesXFirst))")
        }
    }

    /// Returns the label of the connection that is usable at the end; the loser is closed exactly once.
    private func completeBoth(local: String, remote: String, remoteKey: Data, localKey: Data, xInitiatedLocally: Bool, xFirst: Bool) throws -> String {
        let pins = Pins()
        pinned(pins, remote, remoteKey)
        let registry = makeRegistry(local: local, pins: pins, revocations: Revocations(), sink: Sink())
        let x = begin(registry, locally: xInitiatedLocally), y = begin(registry, locally: !xInitiatedLocally)
        let cx = Channel(peer: remote, key: remoteKey), cy = Channel(peer: remote, key: remoteKey)
        let order: [(TlsAttemptID, Channel)] = xFirst ? [(x, cx), (y, cy)] : [(y, cy), (x, cx)]
        var sessions: [TlsAttemptID: TlsSession] = [:]
        for (id, channel) in order { sessions[id] = registry.registerForTesting(id, channel: channel) }
        let usable = [("X", x, cx), ("Y", y, cy)].filter { registry.state(of: $0.1) == .authenticated }
        XCTAssertEqual(usable.count, 1, "exactly one connection stays")
        for (_, id, channel) in [("X", x, cx), ("Y", y, cy)] where registry.state(of: id) != .authenticated {
            XCTAssertEqual(channel.closes, 1, "the loser is closed exactly once")
        }
        return usable.first?.0 ?? "none"
    }

    func testARepeatedAttemptAfterTheLoserClosedRegistersNormally() throws {
        let pins = Pins()
        pinned(pins, high, keyHigh)
        let registry = makeRegistry(local: low, pins: pins, revocations: Revocations(), sink: Sink())
        let first = begin(registry, locally: true, expected: high)
        _ = try XCTUnwrap(registry.registerForTesting(first, channel: Channel(peer: high, key: keyHigh)))
        registry.close(first)
        let again = begin(registry, locally: true, expected: high)
        XCTAssertNotNil(registry.registerForTesting(again, channel: Channel(peer: high, key: keyHigh)))
        XCTAssertEqual(registry.state(of: again), .authenticated)
    }

    func testTwoIncomingConnectionsOfTheSamePeerKeepTheFirst() throws {
        let pins = Pins()
        pinned(pins, high, keyHigh)
        let registry = makeRegistry(local: low, pins: pins, revocations: Revocations(), sink: Sink())
        let a = begin(registry, locally: false), b = begin(registry, locally: false)
        let ca = Channel(peer: high, key: keyHigh), cb = Channel(peer: high, key: keyHigh)
        XCTAssertNotNil(registry.registerForTesting(a, channel: ca))
        XCTAssertNil(registry.registerForTesting(b, channel: cb))
        XCTAssertEqual(registry.state(of: b), .rejected(.duplicate))
        XCTAssertEqual(cb.closes, 1)
        XCTAssertEqual(ca.closes, 0)
    }

    // MARK: S5 identity reset

    func testARegistrationWithAReplacedIdentityIsRejected() {
        let pins = Pins()
        pinned(pins, high, keyHigh)
        let registry = makeRegistry(local: low, pins: pins, revocations: Revocations(), sink: Sink())
        let id = begin(registry, locally: false)          // started with ownKey
        changeIdentity(to: Data(repeating: 6, count: 65))   // Reset Identity happened during the handshake
        let channel = Channel(peer: high, key: keyHigh)
        XCTAssertNil(registry.registerForTesting(id, channel: channel))
        XCTAssertEqual(registry.state(of: id), .rejected(.identityChanged))
        XCTAssertEqual(channel.closes, 1)
    }

    func testResetIdentityEndsHandshakesAndSessionsAndLateCompletionsPublishNothing() throws {
        let pins = Pins(), sink = Sink()
        pinned(pins, high, keyHigh)
        let registry = makeRegistry(local: low, pins: pins, revocations: Revocations(), sink: sink)
        let running = begin(registry, locally: true, expected: high)
        let established = begin(registry, locally: false)
        let session = try XCTUnwrap(registry.registerForTesting(established, channel: Channel(peer: high, key: keyHigh)))
        registry.abortAll()
        XCTAssertFalse(session.isUsable)
        XCTAssertEqual(registry.state(of: running), .rejected(.aborted))
        let late = Channel(peer: high, key: keyHigh)
        XCTAssertNil(registry.registerForTesting(running, channel: late))
        XCTAssertEqual(late.closes, 1)
        XCTAssertEqual(sink.registered.count, 1)
    }

    // MARK: composition with the real Forget lifecycle

    /// The real TrustLifecycle over a real MacTrustRegistry, with the registry hooked to `Effects.endSession` the way the coordinator does it. When Forget returns, the
    /// session is not usable, and a late registration of the same peer is rejected.
    func testAfterTheRealForgetReturnsNoSessionOfThePeerIsUsable() throws {
        let service = "dev.bridgey.tests.tlsregistry.\(UUID().uuidString)"
        let trust = MacTrustRegistry(service: service, migrating: [], revocations: nil, keychain: FakeKeychain())
        let peerKey = P256.Signing.PrivateKey().publicKey.x963Representation
        let peer = UUID().uuidString.lowercased()
        XCTAssertEqual(trust.replacePin(deviceID: peer, expected: .absent, identityKey: peerKey.base64EncodedString(), name: "Phone", verifiedPlatform: "android", at: Date()), .created(deviceID: peer))
        let registry = makeRegistry(local: low, pins: TlsPinDirectory(trust: trust), revocations: TlsRevocationView(trust: trust), sink: Sink(),
                                    generation: { trust.trustGeneration(of: $0) })
        let id = begin(registry, locally: true, expected: peer)
        let channel = Channel(peer: peer, key: peerKey)
        let session = try XCTUnwrap(registry.registerForTesting(id, channel: channel))
        XCTAssertTrue(session.isUsable)

        var effects = TrustLifecycle.Effects()
        effects.endSession = { registry.abort(peer: $0) }
        let lifecycle = TrustLifecycle(registry: DeviceRegistry(trust: trust), productName: "Telun", effects: effects)
        XCTAssertEqual(lifecycle.forget(peer), .completed)

        XCTAssertFalse(session.isUsable)
        XCTAssertFalse(session.send(Data([1])))
        XCTAssertEqual(channel.closes, 1)
        let late = Channel(peer: peer, key: peerKey)
        let lateID = begin(registry, locally: false)
        XCTAssertNil(registry.registerForTesting(lateID, channel: late), "the pin is gone")
        XCTAssertEqual(late.closes, 1)
    }
}
#endif
