import XCTest
@testable import TelunTlsAuth

/// Audit of charge-and-release (interfaces.md section 4.4). What these tests PROVE: the accounting rules of the pure limiter and of the machines, with a fake clock,
/// including parallel callers. What they do NOT prove: behaviour under real network load, real timing, NAT, IPv6 /64 in the field, or P9-scale floods (TLS-27).
final class LimiterAuditTests: XCTestCase {
    private func ipv4(_ last: UInt8) -> RemoteAddress { .ipv4([192, 168, 0, last]) }

    // 1 and 2: atomic accounting, parallel handshakes cannot get past the limit

    func testParallelReservationsFromOneUnknownSourceNeverExceedTheLimit() {
        let p = Pair()
        let granted = NSLock(); var permits: [SigningPermit] = []
        DispatchQueue.concurrentPerform(iterations: 400) { _ in
            if let permit = p.budget.reserve(p.address) { granted.lock(); permits.append(permit); granted.unlock() }
        }
        XCTAssertEqual(permits.count, 5, "exactly the unknown per-source limit, however many callers race")
    }

    func testParallelReservationsAcrossManySourcesNeverExceedTheGlobalUnknownShare() {
        let p = Pair()
        let lock = NSLock(); var count = 0
        DispatchQueue.concurrentPerform(iterations: 200) { i in
            if p.budget.reserve(self.ipv4(UInt8(10 + i % 150))) != nil { lock.lock(); count += 1; lock.unlock() }
        }
        XCTAssertEqual(count, 10, "G - R = 10 global charges for unknown sources, whatever the interleaving")
    }

    func testParallelReserveAndSettleLeavesNoLeakAndNoNegativeCount() {
        let p = Pair()
        DispatchQueue.concurrentPerform(iterations: 2000) { _ in
            if let permit = p.budget.reserve(p.address) { permit.settle(authenticated: true) }
        }
        // Every successful handshake released its own charge exactly once: the known source has its full allowance again.
        XCTAssertEqual((0..<12).compactMap { _ in p.budget.reserve(p.address) }.count, 10)
    }

    func testChargeIsTakenBeforeTheSignatureIsRequested() {
        let p = Pair(); var m = AcceptorMachine(environment: p.acceptorEnvironment)
        _ = m.handle(.tlsReady(p.acceptorFacts()))
        let r = m.handle(.bytes(hello(dialer: p.dialerID, acceptor: p.acceptorID)))
        XCTAssertTrue(actionsContain(r) { if case .requestSignature = $0 { return true } else { return false } })
        XCTAssertEqual((0..<8).compactMap { _ in p.budget.reserve(p.address) }.count, 4, "at the moment the signer is asked the charge already exists")
    }

    // 3 and 4: released exactly once, nothing can damage the budget

    func testSettlingTwiceNeverReleasesAnotherPermitsCharge() {
        let p = Pair()
        let first = p.budget.reserve(p.address)!, second = p.budget.reserve(p.address)!
        first.settle(authenticated: true); first.settle(authenticated: true); first.settle(authenticated: false)
        _ = second
        // The source is known now (limit 10), one charge (the second permit's) is outstanding, so 9 more fit and the 10th does not.
        XCTAssertEqual((0..<12).compactMap { _ in p.budget.reserve(p.address) }.count, 9)
    }

    func testAChargeThatExpiredIsNotReleasedAgainBySuccessOfItsOldPermit() {
        let p = Pair()
        let old = p.budget.reserve(p.address)!
        p.clock.advance(10.1)                                        // the charge has aged out
        let fresh = (0..<5).compactMap { _ in p.budget.reserve(p.address) }
        XCTAssertEqual(fresh.count, 5)
        old.settle(authenticated: true)                              // late success of the old handshake: its own (gone) charge only
        XCTAssertEqual(fresh.count, 5)
        XCTAssertEqual((0..<8).compactMap { _ in p.budget.reserve(p.address) }.count, 5, "the fresh charges are intact; the address is known after the late success (limit 10), so five more fit")
    }

    func testAnAbandonedHandshakeLeavesItsChargeUntilTheWindowExpires() {
        let p = Pair()
        autoreleasepool {
            var m = AcceptorMachine(environment: p.acceptorEnvironment)
            _ = m.handle(.tlsReady(p.acceptorFacts()))
            _ = m.handle(.bytes(hello(dialer: p.dialerID, acceptor: p.acceptorID)))     // charged, then the machine is dropped without any event
        }
        XCTAssertEqual((0..<8).compactMap { _ in p.budget.reserve(p.address) }.count, 4)
        p.clock.advance(10.1)
        XCTAssertEqual((0..<8).compactMap { _ in p.budget.reserve(p.address) }.count, 5)
    }

    func testEveryTerminationPathAfterTheChargeSettlesItAsFailed() {
        // timeout, EOF, revocation event and a bad signature: the charge stays, the address does not become known, nothing is released twice.
        let events: [(String, (inout AcceptorMachine, Pair) -> Void)] = [
            ("handshake timeout", { m, _ in _ = m.handle(.timer(.handshakeTimeout)) }),
            ("peer closed", { m, _ in _ = m.handle(.peerClosed) }),
            ("revocation", { m, p in _ = m.handle(.revocationChanged(deviceID: p.dialerID)) }),
            ("signer refused", { m, _ in _ = m.handle(.signature(.userInteractionRequired)) }),
        ]
        for (name, terminate) in events {
            let p = Pair(); var m = AcceptorMachine(environment: p.acceptorEnvironment)
            _ = m.handle(.tlsReady(p.acceptorFacts())); _ = m.handle(.bytes(hello(dialer: p.dialerID, acceptor: p.acceptorID)))
            terminate(&m, p)
            XCTAssertEqual((0..<8).compactMap { _ in p.budget.reserve(p.address) }.count, 4, name)
            XCTAssertFalse(p.known.isKnown(p.address), name)
        }
    }

    // 6, 7: success is not a licence for unlimited pre-authentication signing, and a claim is not a credential

    func testAnAuthenticatedSourceStillOnlyGetsItsFiniteKnownAllowanceOfUnresolvedSignatures() {
        let p = Pair(); p.known.markAuthenticated(p.address)
        var requested = 0
        for _ in 0..<30 {
            var m = AcceptorMachine(environment: p.acceptorEnvironment)
            _ = m.handle(.tlsReady(p.acceptorFacts()))
            if actionsContain(m.handle(.bytes(hello(dialer: p.dialerID, acceptor: p.acceptorID))), { if case .requestSignature = $0 { return true } else { return false } }) { requested += 1 }
        }
        XCTAssertEqual(requested, 10, "a known source can have at most knownPerSource unresolved signatures per window")
    }

    func testAValidPinnedIdentityClaimFromUnknownAddressesCannotReachTheReservedSlice() {
        let p = Pair(); var requested = 0
        for last in 1...14 {
            var m = AcceptorMachine(environment: p.acceptorEnvironment)
            let facts = TlsFacts(exporter: p.exporter, ownLeafPublicKey: p.acceptorLeaf, peerLeafPublicKey: p.dialerLeaf, remote: Endpoint(address: ipv4(UInt8(100 + last)), port: 1))
            _ = m.handle(.tlsReady(facts))
            if actionsContain(m.handle(.bytes(hello(dialer: p.dialerID, acceptor: p.acceptorID))), { if case .requestSignature = $0 { return true } else { return false } }) { requested += 1 }
        }
        XCTAssertEqual(requested, 10, "claiming a pinned id gives an unknown address only the general share of the global budget (G - R)")
    }

    // 8: the documented residual risk

    func testResidualRiskAnAttackerBehindTheLegitimatePeersAddressCanExhaustItsPerSourceBudget() {
        let p = Pair()
        p.known.markAuthenticated(p.address)                                           // the legitimate peer authenticated earlier
        for _ in 0..<10 { _ = p.budget.reserve(p.address) }                           // an attacker with the same source address burns the known allowance
        var m = AcceptorMachine(environment: p.acceptorEnvironment)
        _ = m.handle(.tlsReady(p.acceptorFacts()))
        let r = m.handle(.bytes(hello(dialer: p.dialerID, acceptor: p.acceptorID)))
        XCTAssertFalse(actionsContain(r) { if case .requestSignature = $0 { return true } else { return false } }, "KNOWN LIMITATION: the legitimate peer is refused until the window passes")
    }
}
