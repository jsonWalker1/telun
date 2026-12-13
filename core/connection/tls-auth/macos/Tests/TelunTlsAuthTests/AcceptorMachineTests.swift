import CryptoKit
import XCTest
@testable import TelunTlsAuth

final class AcceptorMachineTests: XCTestCase {
    private func context(_ p: Pair, role: Role, exporter: Data? = nil, dialerID: String? = nil) -> Data {
        TlsAuthContext.bytes(role: role, version: 1, purpose: TlsAuthLimits.purposeControl, dialerID: dialerID ?? p.dialerID, acceptorID: p.acceptorID, dialerLeaf: p.dialerLeaf, acceptorLeaf: p.acceptorLeaf,
                             dialerIdentity: p.dialerSigner.publicKey, acceptorIdentity: p.acceptorSigner.publicKey, exporter: exporter ?? p.exporter)
    }
    private func start(_ p: Pair) -> AcceptorMachine {
        var m = AcceptorMachine(environment: p.acceptorEnvironment)
        _ = m.handle(.tlsReady(p.acceptorFacts()))
        return m
    }
    private func isSilentClose(_ actions: [MachineAction]) -> Bool {
        actions.count == 1 && { if case .closeSilently = actions[0] { return true } else { return false } }()
    }
    private func noSend(_ actions: [MachineAction]) -> Bool { !actionsContain(actions) { if case .send = $0 { return true } else { return false } } }
    private func requestedContext(_ actions: [MachineAction]) -> (Data, SignInteraction)? {
        for a in actions { if case let .requestSignature(c, interaction) = a { return (c, interaction) } }
        return nil
    }
    private func dialerFrame(_ p: Pair, exporter: Data? = nil, key: P256.Signing.PrivateKey? = nil) -> Data {
        let sig = try! (key ?? p.dialerSigner.key).signature(for: context(p, role: .dialer, exporter: exporter)).derRepresentation
        return TlsAuthCodec.encode(.authDialer(signature: sig))
    }
    /// Drives the acceptor to the point where it waits for the dialer's signature.
    private func signed(_ p: Pair) -> (AcceptorMachine, [MachineAction]) {
        var m = start(p)
        let r = m.handle(.bytes(hello(dialer: p.dialerID, acceptor: p.acceptorID)))
        let ctx = requestedContext(r)!.0
        let sig = try! p.acceptorSigner.key.signature(for: ctx).derRepresentation
        let actions = m.handle(.signature(.signed(der: sig)))      // evaluate BEFORE returning a copy of the mutated machine
        return (m, actions)
    }

    func testHappyPathSendsExactlyTheExpectedFramesAndAuthenticates() {
        let p = Pair()
        var m = start(p)
        let r1 = m.handle(.bytes(hello(dialer: p.dialerID, acceptor: p.acceptorID)))
        let (ctx, interaction) = requestedContext(r1)!
        XCTAssertEqual(ctx, context(p, role: .acceptor))
        XCTAssertEqual(interaction, .forbidden, "an inbound-triggered signature must never be allowed to prompt")
        XCTAssertTrue(noSend(r1), "the acceptor sends nothing before it has decided to sign")
        let sig = try! p.acceptorSigner.key.signature(for: ctx).derRepresentation
        let r2 = m.handle(.signature(.signed(der: sig)))
        XCTAssertTrue(actionsContain(r2) { if case .send(let d) = $0 { return d == TlsAuthCodec.encode(.authAcceptor(signature: sig)) } else { return false } })
        let r3 = m.handle(.bytes(dialerFrame(p)))
        XCTAssertTrue(actionsContain(r3) { if case .send(let d) = $0 { return d == TlsAuthCodec.encode(.ok) } else { return false } })
        XCTAssertTrue(actionsContain(r3) { if case .authenticated(let peer, let left) = $0 { return peer.deviceID == p.dialerID && left.isEmpty } else { return false } })
        XCTAssertTrue(p.known.isKnown(p.address), "a successful tls.auth makes the address known, in memory only")
    }

    func testTheSuccessReleasesTheChargeSoAnUnlimitedNumberOfSequentialDialsPass() {
        let p = Pair()
        for _ in 0..<12 {
            let (m0, _) = signed(p)
            var m = m0
            XCTAssertTrue(actionsContain(m.handle(.bytes(dialerFrame(p)))) { if case .authenticated = $0 { return true } else { return false } })
        }
    }

    // CR-2: the acceptor stays fail-closed; an unavailable store is refused silently with its own (transient) reason, never as unpinnedDialer or revoked.
    private func silentReason(_ actions: [MachineAction]) -> LocalReason? {
        guard actions.count == 1, case let .closeSilently(reason, _) = actions[0] else { return nil }
        return reason
    }

    func testAnUnavailableStoreIsRefusedSilentlyBeforeAnythingIsSigned() {
        for which in ["pin", "revocation"] {
            let p = Pair(); var m = start(p)
            if which == "pin" { p.acceptorPins.unavailable = true } else { p.acceptorRevocations.unavailable = true }
            let r = m.handle(.bytes(hello(dialer: p.dialerID, acceptor: p.acceptorID)))
            XCTAssertEqual(silentReason(r), .storeUnavailable, which); XCTAssertEqual(p.acceptorSigner.calls, 0, "nothing was signed")
        }
        let absent = Pair(); absent.acceptorPins.peers[absent.dialerID] = nil
        var m1 = start(absent); XCTAssertEqual(silentReason(m1.handle(.bytes(hello(dialer: absent.dialerID, acceptor: absent.acceptorID)))), .unpinnedDialer)
        let pending = Pair(); pending.acceptorRevocations.pending = [pending.dialerID]
        var m2 = start(pending); XCTAssertEqual(silentReason(m2.handle(.bytes(hello(dialer: pending.dialerID, acceptor: pending.acceptorID)))), .revoked)
    }

    func testAnUnavailableStoreBeforeOkNeverSendsOkOrAuthenticates() {
        for which in ["pin", "revocation"] {
            let p = Pair(); var (m, _) = signed(p)
            if which == "pin" { p.acceptorPins.unavailable = true } else { p.acceptorRevocations.unavailable = true }
            let r = m.handle(.bytes(dialerFrame(p)))
            XCTAssertEqual(silentReason(r), .storeUnavailable, which); XCTAssertTrue(noSend(r))
        }
    }

    // MARK: refusals are silent and identical

    func testEveryRefusalBeforeSigningIsASilentCloseWithNoReplyAndNoSignatureRequest() {
        let p = Pair()
        let cases: [(String, Data)] = [
            ("another acceptor id", hello(dialer: p.dialerID, acceptor: "someone-else")),
            ("unpinned dialer", hello(dialer: "stranger", acceptor: p.acceptorID)),
            ("equal ids", hello(dialer: p.acceptorID, acceptor: p.acceptorID)),
            ("unsupported version 2", hello(version: 2, dialer: p.dialerID, acceptor: p.acceptorID)),
            ("version 0", hello(version: 0, dialer: p.dialerID, acceptor: p.acceptorID)),
            ("not a frame", Data("GET / HTTP/1.1\r\n\r\n".utf8)),
            ("auth_dialer as the first frame", TlsAuthCodec.encode(.authDialer(signature: Data([1, 2])))),
            ("ok as the first frame", TlsAuthCodec.encode(.ok)),
            ("oversize frame", Data([0, 0, 0xFF, 0xFF, 1])),
        ]
        for (name, bytes) in cases {
            var m = start(p)
            let r = m.handle(.bytes(bytes))
            XCTAssertTrue(isSilentClose(r), name)
            XCTAssertNil(requestedContext(r), "\(name): no signature may be requested")
        }
        XCTAssertEqual((0..<5).compactMap { _ in p.budget.reserve(p.address) }.count, 5, "refusals before the signing decision must not charge the budget")
    }

    func testPendingRevocationAtHelloIsASilentCloseAndNeverSigns() {
        let p = Pair(); p.acceptorRevocations.pending = [p.dialerID]
        var m = start(p)
        let r = m.handle(.bytes(hello(dialer: p.dialerID, acceptor: p.acceptorID)))
        XCTAssertTrue(isSilentClose(r)); XCTAssertNil(requestedContext(r))
    }

    func testBlockedPeerIsNotPinned() {
        let p = Pair(); p.acceptorPins.peers[p.dialerID] = nil
        var m = start(p)
        XCTAssertTrue(isSilentClose(m.handle(.bytes(hello(dialer: p.dialerID, acceptor: p.acceptorID)))))
    }

    func testBudgetExhaustionIsASilentCloseWithoutASignature() {
        let p = Pair()
        let held = (0..<5).compactMap { _ in p.budget.reserve(p.address) }
        XCTAssertEqual(held.count, 5)
        var m = start(p)
        let r = m.handle(.bytes(hello(dialer: p.dialerID, acceptor: p.acceptorID)))
        XCTAssertTrue(isSilentClose(r)); XCTAssertNil(requestedContext(r))
    }

    func testSilentCloseCarriesTheDeadlineFromConfiguration() {
        let p = Pair()
        var m = start(p)
        let r = m.handle(.bytes(Data([0, 0, 0xFF, 0xFF, 1])))
        if case let .closeSilently(_, deadline) = r[0] { XCTAssertEqual(deadline, p.limits.silentCloseDeadline) } else { XCTFail() }
    }

    func testBytesBeforeTlsReadyAreRefused() {
        let p = Pair()
        var m = AcceptorMachine(environment: p.acceptorEnvironment)
        XCTAssertTrue(isSilentClose(m.handle(.bytes(hello(dialer: p.dialerID, acceptor: p.acceptorID)))))
    }

    func testTlsReadyStartsTheHelloAndHandshakeTimers() {
        let p = Pair()
        var m = AcceptorMachine(environment: p.acceptorEnvironment)
        let r = m.handle(.tlsReady(p.acceptorFacts()))
        let timers = r.compactMap { a -> (TimerKind, TimeInterval)? in if case let .startTimer(k, t) = a { return (k, t) } else { return nil } }
        XCTAssertEqual(timers.map { $0.0 }.sorted { "\($0)" < "\($1)" }, [.handshakeTimeout, .helloTimeout])
        XCTAssertEqual(timers.first(where: { $0.0 == .helloTimeout })?.1, 2)
        XCTAssertEqual(timers.first(where: { $0.0 == .handshakeTimeout })?.1, 5)
    }

    func testHelloTimeoutAndHandshakeTimeoutAreSilentCloses() {
        let p = Pair()
        var m = start(p)
        XCTAssertTrue(isSilentClose(m.handle(.timer(.helloTimeout))))
        let (s, _) = signed(p); var m2 = s
        XCTAssertTrue(isSilentClose(m2.handle(.timer(.handshakeTimeout))))
    }

    func testAStaleHelloTimerAfterHelloWasReceivedIsIgnored() {
        let p = Pair()
        var m = start(p)
        _ = m.handle(.bytes(hello(dialer: p.dialerID, acceptor: p.acceptorID)))
        XCTAssertTrue(m.handle(.timer(.helloTimeout)).isEmpty)
    }

    // MARK: ordering and pipelining

    func testPipelinedBytesBehindHelloAreAProtocolViolation() {
        let p = Pair()
        var m = start(p)
        let r = m.handle(.bytes(hello(dialer: p.dialerID, acceptor: p.acceptorID) + Data([0x10, 0x20, 0x30])))
        XCTAssertTrue(isSilentClose(r)); XCTAssertNil(requestedContext(r))
    }

    func testApplicationBytesBeforeOkNeverAuthenticate() {
        let p = Pair()
        var (m, _) = signed(p)
        let r = m.handle(.bytes(Data([0, 0, 0, 5, 0x10, 1, 2, 3, 4])))      // an application-looking frame
        XCTAssertTrue(isSilentClose(r))
        XCTAssertFalse(actionsContain(r) { if case .authenticated = $0 { return true } else { return false } })
    }

    func testBytesBehindAuthDialerAreAViolationAndNoOkIsSent() {
        let p = Pair()
        var (m, _) = signed(p)
        let r = m.handle(.bytes(dialerFrame(p) + Data([0x99])))
        XCTAssertTrue(isSilentClose(r)); XCTAssertTrue(noSend(r))
    }

    func testASecondHelloAfterSigningIsRefusedAndTheSignerIsNotAskedAgain() {
        let p = Pair()
        var (m, _) = signed(p)
        let r = m.handle(.bytes(hello(dialer: p.dialerID, acceptor: p.acceptorID)))
        XCTAssertTrue(isSilentClose(r)); XCTAssertNil(requestedContext(r))
    }

    func testAnEventAfterTheMachineClosedProducesNothing() {
        let p = Pair()
        var m = start(p)
        _ = m.handle(.bytes(Data([0, 0, 0xFF, 0xFF, 1])))
        XCTAssertTrue(m.handle(.bytes(hello(dialer: p.dialerID, acceptor: p.acceptorID))).isEmpty)
        XCTAssertTrue(m.handle(.timer(.handshakeTimeout)).isEmpty)
    }

    func testFragmentedHelloIsReassembled() {
        let p = Pair()
        var m = start(p)
        let all = hello(dialer: p.dialerID, acceptor: p.acceptorID)
        var request: (Data, SignInteraction)?
        for byte in all { request = request ?? requestedContext(m.handle(.bytes(Data([byte])))) }
        XCTAssertNotNil(request)
    }

    // MARK: dialer signature failures

    func testForgedReplayedAndRelayedDialerSignaturesAreSilentClosesAndKeepTheCharge() {
        let p = Pair()
        let other = P256.Signing.PrivateKey()
        let bad: [(String, Data)] = [("forged", dialerFrame(p, key: other)),
                                     ("replayed or relayed (another exporter)", dialerFrame(p, exporter: Data(repeating: 9, count: 32)))]
        for (name, frame) in bad {
            var (m, _) = signed(p)
            let r = m.handle(.bytes(frame))
            XCTAssertTrue(isSilentClose(r), name); XCTAssertTrue(noSend(r), name)
        }
        XCTAssertEqual((0..<8).compactMap { _ in p.budget.reserve(p.address) }.count, 3, "two failed handshakes keep two of the five charges")
        XCTAssertFalse(p.known.isKnown(p.address), "a failed handshake never makes an address known")
    }

    func testASignatureForAnotherDeviceIdDoesNotVerify() {
        let p = Pair()
        var (m, _) = signed(p)
        let sig = try! p.dialerSigner.key.signature(for: context(p, role: .dialer, dialerID: "phone-0002")).derRepresentation
        XCTAssertTrue(isSilentClose(m.handle(.bytes(TlsAuthCodec.encode(.authDialer(signature: sig))))))
    }

    func testAnAcceptorSignatureReflectedBackAsTheDialersIsRejected() {
        let p = Pair()
        var (m, actions) = signed(p)
        guard case let .send(frame)? = actions.first(where: { if case .send = $0 { return true } else { return false } }) else { return XCTFail() }
        var buffer = frame
        guard case let .authAcceptor(sig)? = try? TlsAuthCodec.decode(&buffer, cap: 1024) else { return XCTFail() }
        XCTAssertTrue(isSilentClose(m.handle(.bytes(TlsAuthCodec.encode(.authDialer(signature: sig))))), "role separation: the acceptor's own signature is not a dialer signature")
    }

    // MARK: revocation and TOCTOU

    func testRevocationAppearingBetweenTheCheckAndTheSignatureStopsTheSignature() {
        let p = Pair()
        var m = start(p)
        let r1 = m.handle(.bytes(hello(dialer: p.dialerID, acceptor: p.acceptorID)))
        let ctx = requestedContext(r1)!.0
        p.acceptorRevocations.pending = [p.dialerID]            // forget completes while the signer works
        let r2 = m.handle(.signature(.signed(der: try! p.acceptorSigner.key.signature(for: ctx).derRepresentation)))
        XCTAssertTrue(isSilentClose(r2)); XCTAssertTrue(noSend(r2), "no auth_acceptor may be sent for a revoked peer")
    }

    func testRevocationAppearingBeforeOkStopsTheOk() {
        let p = Pair()
        var (m, _) = signed(p)
        p.acceptorRevocations.pending = [p.dialerID]
        let r = m.handle(.bytes(dialerFrame(p)))
        XCTAssertTrue(isSilentClose(r)); XCTAssertTrue(noSend(r))
        XCTAssertFalse(p.known.isKnown(p.address))
    }

    func testPinRemovedBeforeOkStopsTheOk() {
        let p = Pair()
        var (m, _) = signed(p)
        p.acceptorPins.peers[p.dialerID] = nil
        XCTAssertTrue(noSend(m.handle(.bytes(dialerFrame(p)))))
    }

    func testRevocationChangedEventAbortsTheHandshakeInEveryWaitingState() {
        let p = Pair()
        var a = start(p)
        _ = a.handle(.bytes(hello(dialer: p.dialerID, acceptor: p.acceptorID)))                  // awaiting the signature
        XCTAssertTrue(isSilentClose(a.handle(.revocationChanged(deviceID: p.dialerID))))
        var (b, _) = signed(p)                                                                   // awaiting the dialer
        XCTAssertTrue(isSilentClose(b.handle(.revocationChanged(deviceID: p.dialerID))))
        var c = start(p)
        XCTAssertTrue(c.handle(.revocationChanged(deviceID: "someone-else")).isEmpty, "a forget of another device is none of this handshake's business")
    }

    // MARK: signer outcomes

    func testEverySignerRefusalIsASilentCloseAndTheSignerIsAskedOnlyOnce() {
        let outcomes: [SignOutcome] = [.userInteractionRequired, .temporarilyUnavailable(.keyStoreLocked), .temporarilyUnavailable(.hardwareBusy), .permanentFailure(.keyMissing), .permanentFailure(.signatureError)]
        for outcome in outcomes {
            let p = Pair()
            var m = start(p)
            _ = m.handle(.bytes(hello(dialer: p.dialerID, acceptor: p.acceptorID)))
            let r = m.handle(.signature(outcome))
            XCTAssertTrue(isSilentClose(r), "\(outcome)"); XCTAssertTrue(noSend(r)); XCTAssertNil(requestedContext(r))
            XCTAssertTrue(m.handle(.signature(.signed(der: Data([1])))).isEmpty, "no later event can revive a closed handshake")
        }
    }

    func testClosingTheConnectionBeforeOkIsASilentCloseAndLeavesTheChargeInPlace() {
        let p = Pair()
        var (m, _) = signed(p)
        XCTAssertTrue(isSilentClose(m.handle(.peerClosed)))
        XCTAssertEqual((0..<8).compactMap { _ in p.budget.reserve(p.address) }.count, 4)
        XCTAssertFalse(p.known.isKnown(p.address))
    }
}
