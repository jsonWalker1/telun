import CryptoKit
import XCTest
@testable import TelunTlsAuth

final class DialerMachineTests: XCTestCase {
    private func context(_ p: Pair, role: Role, exporter: Data? = nil) -> Data {
        TlsAuthContext.bytes(role: role, version: 1, purpose: TlsAuthLimits.purposeControl, dialerID: p.dialerID, acceptorID: p.acceptorID, dialerLeaf: p.dialerLeaf, acceptorLeaf: p.acceptorLeaf,
                             dialerIdentity: p.dialerSigner.publicKey, acceptorIdentity: p.acceptorSigner.publicKey, exporter: exporter ?? p.exporter)
    }
    private func start(_ p: Pair) -> (DialerMachine, [MachineAction]) {
        var m = DialerMachine(environment: p.dialerEnvironment, intendedAcceptorID: p.acceptorID)
        let r = m.handle(.tlsReady(p.dialerFacts()))
        return (m, r)
    }
    private func acceptorFrame(_ p: Pair, key: P256.Signing.PrivateKey? = nil, exporter: Data? = nil) -> Data {
        TlsAuthCodec.encode(.authAcceptor(signature: try! (key ?? p.acceptorSigner.key).signature(for: context(p, role: .acceptor, exporter: exporter)).derRepresentation))
    }
    private func requested(_ actions: [MachineAction]) -> (Data, SignInteraction)? {
        for a in actions { if case let .requestSignature(c, i) = a { return (c, i) } }
        return nil
    }
    private func closeFailure(_ actions: [MachineAction]) -> TlsAuthFailure? {
        for a in actions { if case let .close(f) = a { return f } }
        return nil
    }
    private func noSend(_ actions: [MachineAction]) -> Bool { !actionsContain(actions) { if case .send = $0 { return true } else { return false } } }
    /// Drives the dialer to the point where it has sent auth_dialer and waits for ok.
    private func signedState(_ p: Pair) -> DialerMachine {
        var (m, _) = start(p)
        let r = m.handle(.bytes(acceptorFrame(p)))
        let ctx = requested(r)!.0
        _ = m.handle(.signature(.signed(der: try! p.dialerSigner.key.signature(for: ctx).derRepresentation)))
        return m
    }

    func testTlsReadySendsHelloNamingBothIdsAndRequestsNoSignature() {
        let p = Pair()
        let (_, r) = start(p)
        XCTAssertTrue(actionsContain(r) { if case .send(let d) = $0 { return d == hello(dialer: p.dialerID, acceptor: p.acceptorID) } else { return false } })
        XCTAssertNil(requested(r), "the dialer never signs before the acceptor has proven itself")
    }

    func testAcceptorFirstThenTheDialerSignsOnceWithAForbiddenInteraction() {
        let p = Pair()
        var (m, _) = start(p)
        let r = m.handle(.bytes(acceptorFrame(p)))
        let (ctx, interaction) = requested(r)!
        XCTAssertEqual(ctx, context(p, role: .dialer))
        XCTAssertEqual(interaction, .forbidden, "reconnecting must never raise a system dialog")
        let sig = try! p.dialerSigner.key.signature(for: ctx).derRepresentation
        let r2 = m.handle(.signature(.signed(der: sig)))
        XCTAssertTrue(actionsContain(r2) { if case .send(let d) = $0 { return d == TlsAuthCodec.encode(.authDialer(signature: sig)) } else { return false } })
        let r3 = m.handle(.bytes(TlsAuthCodec.encode(.ok)))
        XCTAssertTrue(actionsContain(r3) { if case .authenticated(let peer, let left) = $0 { return peer.deviceID == p.acceptorID && left.isEmpty } else { return false } })
    }

    // MARK: a rogue or wrong acceptor never gets a dialer signature

    func testAnInvalidAcceptorSignatureIsRefusedAtThatEndpointAndTheDialerNeverSigns() {
        let p = Pair()
        let rogue = P256.Signing.PrivateKey()
        let cases: [(String, Data)] = [("a rogue key", acceptorFrame(p, key: rogue)), ("a relayed exporter", acceptorFrame(p, exporter: Data(repeating: 1, count: 32))),
                                       ("a dialer-role signature", TlsAuthCodec.encode(.authAcceptor(signature: try! p.acceptorSigner.key.signature(for: context(p, role: .dialer)).derRepresentation)))]
        for (name, frame) in cases {
            var (m, _) = start(p)
            let r = m.handle(.bytes(frame))
            XCTAssertEqual(closeFailure(r), .endpointRefused(Endpoint(address: .ipv4([192, 168, 0, 221]), port: 42900)), name)
            XCTAssertNil(requested(r), "\(name): no dialer signature may be requested"); XCTAssertTrue(noSend(r))
        }
        XCTAssertEqual(p.dialerSigner.calls, 0)
    }

    func testNoPinIsPermanentAndRevocationIsPermanentAndNeverSigns() {
        let p = Pair(); p.dialerPins.peers[p.acceptorID] = nil
        var (m, _) = start(p)
        XCTAssertEqual(closeFailure(m.handle(.bytes(acceptorFrame(p)))), .permanent(.noPin))
        let q = Pair(); q.dialerRevocations.pending = [q.acceptorID]
        var (n, r0) = start(q)
        XCTAssertEqual(closeFailure(r0) ?? closeFailure(n.handle(.bytes(acceptorFrame(q)))), .permanent(.revocationPending))
        XCTAssertEqual(q.dialerSigner.calls, 0)
    }

    func testRevocationBeforeDialingNeverSendsHello() {
        let p = Pair(); p.dialerRevocations.pending = [p.acceptorID]
        let (_, r) = start(p)
        XCTAssertEqual(closeFailure(r), .permanent(.revocationPending)); XCTAssertTrue(noSend(r))
    }

    func testAcceptorClosingSilentlyIsTransient() {
        let p = Pair()
        var (m, _) = start(p)
        XCTAssertEqual(closeFailure(m.handle(.peerClosed)), .transient(.acceptorClosedSilently))
        var (n, _) = start(p)
        XCTAssertEqual(closeFailure(n.handle(.timer(.handshakeTimeout))), .transient(.network))
    }

    func testPipelinedBytesBehindAuthAcceptorAreAProtocolViolation() {
        let p = Pair()
        var (m, _) = start(p)
        let r = m.handle(.bytes(acceptorFrame(p) + Data([0x10, 0x00])))
        XCTAssertNotNil(closeFailure(r)); XCTAssertNil(requested(r))
    }

    func testAnOkBeforeTheDialerSignedIsRefused() {
        let p = Pair()
        var (m, _) = start(p)
        let r = m.handle(.bytes(TlsAuthCodec.encode(.ok)))
        XCTAssertNotNil(closeFailure(r))
        XCTAssertFalse(actionsContain(r) { if case .authenticated = $0 { return true } else { return false } }, "a forged ok from a party that never authenticated must not be believed")
    }

    // MARK: signer outcomes

    func testSignerOutcomesMapToFailureClassesAndTheSignerIsNotAskedAgain() {
        let cases: [(SignOutcome, TlsAuthFailure)] = [(.userInteractionRequired, .keyNeedsUserInteraction),
                                                      (.temporarilyUnavailable(.keyStoreLocked), .transient(.keyTemporarilyUnavailable)),
                                                      (.temporarilyUnavailable(.hardwareBusy), .transient(.keyTemporarilyUnavailable)),
                                                      (.permanentFailure(.keyInvalidated), .keyFailed(.keyInvalidated))]
        for (outcome, expected) in cases {
            let p = Pair()
            var (m, _) = start(p)
            _ = m.handle(.bytes(acceptorFrame(p)))
            let r = m.handle(.signature(outcome))
            XCTAssertEqual(closeFailure(r), expected); XCTAssertTrue(noSend(r)); XCTAssertNil(requested(r))
            XCTAssertTrue(m.handle(.signature(.signed(der: Data([1])))).isEmpty)
        }
    }

    // MARK: TOCTOU and ok handling

    func testRevocationAppearingWhileTheSignerWorksStopsAuthDialer() {
        let p = Pair()
        var (m, _) = start(p)
        let ctx = requested(m.handle(.bytes(acceptorFrame(p))))!.0
        p.dialerRevocations.pending = [p.acceptorID]
        let r = m.handle(.signature(.signed(der: try! p.dialerSigner.key.signature(for: ctx).derRepresentation)))
        XCTAssertEqual(closeFailure(r), .permanent(.revocationPending)); XCTAssertTrue(noSend(r))
    }

    func testRevocationChangedEventClosesTheHandshake() {
        let p = Pair()
        var (m, _) = start(p)
        XCTAssertEqual(closeFailure(m.handle(.revocationChanged(deviceID: p.acceptorID))), .permanent(.revocationPending))
    }

    // TA-2: the last look before authenticated.
    func testARevocationAppearingBetweenTheSignatureAndOkNeverAuthenticates() {
        let p = Pair(); var m = signedState(p); p.dialerRevocations.pending = [p.acceptorID]
        let r = m.handle(.bytes(TlsAuthCodec.encode(.ok)))
        XCTAssertTrue(actionsContain(r) { if case .close(.permanent(.revocationPending)) = $0 { return true } else { return false } })
        XCTAssertFalse(actionsContain(r) { if case .authenticated = $0 { return true } else { return false } })
    }

    func testAPinRemovedOrReplacedBetweenTheSignatureAndOkNeverAuthenticates() {
        for replace in [false, true] {
            let p = Pair(); var m = signedState(p)
            if replace { p.dialerPins.peers[p.acceptorID] = PinnedPeer(deviceID: p.acceptorID, identityKey: TestSigner().publicKey) } else { p.dialerPins.peers[p.acceptorID] = nil }
            let r = m.handle(.bytes(TlsAuthCodec.encode(.ok)))
            XCTAssertTrue(actionsContain(r) { if case .close(.permanent(.noPin)) = $0 { return true } else { return false } }, "replace=\(replace)")
            XCTAssertFalse(actionsContain(r) { if case .authenticated = $0 { return true } else { return false } })
        }
    }

    // CR-2: an unavailable store fails CLOSED (nothing is sent, signed or authenticated) but is TRANSIENT; only absent and pending are permanent.
    private func assertFailedClosed(_ name: String, _ expected: TlsAuthFailure, _ r: [MachineAction], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(closeFailure(r), expected, name, file: file, line: line)
        XCTAssertFalse(actionsContain(r) {
            switch $0 { case .send, .requestSignature, .authenticated: return true; default: return false }
        }, "\(name): nothing is sent, signed or authenticated", file: file, line: line)
    }

    func testAnUnavailableStoreFailsClosedAsTransientAtEveryDecisionPoint() {
        let unavailable = TlsAuthFailure.transient(.storeUnavailable)
        // (1) before dialing: the revocation record
        do { let p = Pair(); p.dialerRevocations.unavailable = true
            var m = DialerMachine(environment: p.dialerEnvironment, intendedAcceptorID: p.acceptorID)
            assertFailedClosed("tls ready", unavailable, m.handle(.tlsReady(p.dialerFacts()))) }
        // (2) on auth_acceptor: the pin, then the revocation record
        do { let p = Pair(); var (m, _) = start(p); p.dialerPins.unavailable = true
            assertFailedClosed("acceptor, pin", unavailable, m.handle(.bytes(acceptorFrame(p)))) }
        do { let p = Pair(); var (m, _) = start(p); p.dialerRevocations.unavailable = true
            assertFailedClosed("acceptor, revocation", unavailable, m.handle(.bytes(acceptorFrame(p)))) }
        // (3) after the signature: the revocation record, then the pin
        for which in ["revocation", "pin"] {
            let p = Pair(); var (m, _) = start(p); let ctx = requested(m.handle(.bytes(acceptorFrame(p))))!.0
            if which == "pin" { p.dialerPins.unavailable = true } else { p.dialerRevocations.unavailable = true }
            assertFailedClosed("signature, \(which)", unavailable, m.handle(.signature(.signed(der: try! p.dialerSigner.key.signature(for: ctx).derRepresentation))))
        }
        // (4) at ok (TA-2): the last look before authenticated
        for which in ["revocation", "pin"] {
            let p = Pair(); var m = signedState(p)
            if which == "pin" { p.dialerPins.unavailable = true } else { p.dialerRevocations.unavailable = true }
            assertFailedClosed("ok, \(which)", unavailable, m.handle(.bytes(TlsAuthCodec.encode(.ok))))
        }
    }

    func testAnAbsentPinAndAPendingRevocationRemainPermanentAtEveryDecisionPoint() {
        let noPin = TlsAuthFailure.permanent(.noPin), pending = TlsAuthFailure.permanent(.revocationPending)
        do { let p = Pair(); p.dialerRevocations.pending = [p.acceptorID]
            var m = DialerMachine(environment: p.dialerEnvironment, intendedAcceptorID: p.acceptorID)
            assertFailedClosed("tls ready", pending, m.handle(.tlsReady(p.dialerFacts()))) }
        do { let p = Pair(); var (m, _) = start(p); p.dialerPins.peers[p.acceptorID] = nil; assertFailedClosed("acceptor, absent", noPin, m.handle(.bytes(acceptorFrame(p)))) }
        do { let p = Pair(); var (m, _) = start(p); p.dialerRevocations.pending = [p.acceptorID]; assertFailedClosed("acceptor, pending", pending, m.handle(.bytes(acceptorFrame(p)))) }
        do { let p = Pair(); var (m, _) = start(p); let ctx = requested(m.handle(.bytes(acceptorFrame(p))))!.0
            p.dialerPins.peers[p.acceptorID] = nil
            assertFailedClosed("signature, absent", noPin, m.handle(.signature(.signed(der: try! p.dialerSigner.key.signature(for: ctx).derRepresentation)))) }
        do { let p = Pair(); var m = signedState(p); p.dialerPins.peers[p.acceptorID] = nil; assertFailedClosed("ok, absent", noPin, m.handle(.bytes(TlsAuthCodec.encode(.ok)))) }
        do { let p = Pair(); var m = signedState(p); p.dialerRevocations.pending = [p.acceptorID]; assertFailedClosed("ok, pending", pending, m.handle(.bytes(TlsAuthCodec.encode(.ok)))) }
    }

    func testBytesInTheSameReadAfterOkAreLeftoverForTheApplication() {
        let p = Pair()
        var m = signedState(p)
        let r = m.handle(.bytes(TlsAuthCodec.encode(.ok) + Data([1, 2, 3])))
        XCTAssertTrue(actionsContain(r) { if case .authenticated(_, let left) = $0 { return left == Data([1, 2, 3]) } else { return false } })
    }

    func testEofOrHalfCloseBeforeOkFailsTheHandshake() {
        let p = Pair()
        var m = signedState(p)
        XCTAssertNotNil(closeFailure(m.handle(.peerClosed)))
        var n = signedState(p)
        XCTAssertFalse(actionsContain(n.handle(.peerClosed)) { if case .authenticated = $0 { return true } else { return false } })
    }

    func testAnApplicationFrameWhereOkIsExpectedFails() {
        let p = Pair()
        var m = signedState(p)
        let r = m.handle(.bytes(Data([0, 0, 0, 5, 0x10, 1, 2, 3, 4])))
        XCTAssertNotNil(closeFailure(r))
    }
}
