import XCTest
@testable import TelunTlsAuth

/// Limiter semantics of interfaces.md section 4.4: charge on signature, release on success, no persisted privilege.
final class LimiterTests: XCTestCase {
    private func ipv4(_ last: UInt8) -> RemoteAddress { .ipv4([192, 168, 0, last]) }
    private func ipv6(prefixLast: UInt8, host: UInt8) -> RemoteAddress {
        .ipv6([0x2a, 0x02, 0x83, 0x08, 0x60, 0x92, 0x1c, prefixLast, 0, 0, 0, 0, 0, 0, 0, host])
    }
    private func make(_ limits: TlsAuthLimits = TlsAuthLimits()) -> (FakeClock, KnownSources, SigningBudget, ListenerAdmission) {
        let clock = FakeClock(), known = KnownSources(limits: limits, clock: clock)
        return (clock, known, SigningBudget(limits: limits, clock: clock, known: known), ListenerAdmission(limits: limits, clock: clock, known: known))
    }

    func testDefaultsAreTheP9StartingValues() {
        let l = TlsAuthLimits()
        XCTAssertEqual([l.knownPerSource, l.unknownPerSource, l.globalSignatures, l.reservedForKnown], [10, 5, 20, 10])
        XCTAssertEqual([l.admissionPerUnknownSource, l.maxPending, l.maxPendingPerSource], [20, 64, 8])
        XCTAssertEqual([l.window, l.helloTimeout, l.handshakeTimeout, l.silentCloseDeadline], [10, 2, 5, 0.3])
        XCTAssertEqual(l.knownSourceTTL, 600)
    }

    // MARK: charge and release

    func testNatBurstOfEightSequentialSuccessfulDialsPassesAfterARestartWithNoPriorKnowledge() {
        let (_, known, budget, _) = make()                     // a restart: nothing is known
        let address = ipv4(72)
        XCTAssertFalse(known.isKnown(address))
        for dial in 1...8 {
            guard let permit = budget.reserve(address) else { return XCTFail("dial \(dial) of a legitimate burst was refused") }
            permit.settle(authenticated: true)                 // the dial completes tls.auth: the charge is released
        }
        XCTAssertTrue(known.isKnown(address), "the address becomes known only after a successful tls.auth")
    }

    func testSuccessfulHandshakesDoNotConsumeTheBudgetEvenBeyondTheLimit() {
        let (_, _, budget, _) = make()
        for _ in 0..<100 { budget.reserve(ipv4(72))!.settle(authenticated: true) }
    }

    func testUnresolvedAttemptsAboveTheUnknownLimitAreDeferred() {
        let (_, _, budget, _) = make()
        let permits = (0..<5).map { _ in budget.reserve(ipv4(9)) }
        XCTAssertTrue(permits.allSatisfy { $0 != nil })
        XCTAssertNil(budget.reserve(ipv4(9)), "the sixth concurrent unresolved attempt from an unknown source is deferred")
        permits[0]!.settle(authenticated: true)
        XCTAssertNotNil(budget.reserve(ipv4(9)), "releasing one charge frees one slot")
    }

    func testAnAttackerThatNeverAuthenticatesOnlyAccumulatesChargesUntilTheWindowExpires() {
        let (clock, _, budget, _) = make()
        for _ in 0..<5 { budget.reserve(ipv4(9))!.settle(authenticated: false) }
        XCTAssertNil(budget.reserve(ipv4(9)))
        clock.advance(9.9)
        XCTAssertNil(budget.reserve(ipv4(9)))
        clock.advance(0.2)
        XCTAssertNotNil(budget.reserve(ipv4(9)), "charges age out after the window")
    }

    func testADroppedPermitCountsAsFailed() {
        let (_, _, budget, _) = make()
        for _ in 0..<5 { _ = budget.reserve(ipv4(9)) }          // permits dropped without settle
        XCTAssertNil(budget.reserve(ipv4(9)))
    }

    func testSettleIsIdempotent() {
        let (_, _, budget, _) = make()
        let permit = budget.reserve(ipv4(9))!
        permit.settle(authenticated: true); permit.settle(authenticated: false); permit.settle(authenticated: true)
        for _ in 0..<5 { XCTAssertNotNil(budget.reserve(ipv4(9))) }
    }

    // MARK: known sources

    func testKnownSourceHasTheHigherLimit() {
        let (_, known, budget, _) = make()
        known.markAuthenticated(ipv4(72))
        let permits = (0..<10).map { _ in budget.reserve(ipv4(72)) }
        XCTAssertTrue(permits.allSatisfy { $0 != nil })
        XCTAssertNil(budget.reserve(ipv4(72)))
    }

    func testKnownStateExpiresByTTLAndHasNoPersistenceAPI() {
        let (clock, known, _, _) = make()
        known.markAuthenticated(ipv4(72))
        clock.advance(599); XCTAssertTrue(known.isKnown(ipv4(72)))
        clock.advance(2); XCTAssertFalse(known.isKnown(ipv4(72)))
        // A fresh instance (a restart) starts empty: there is no way to load or save the set.
        XCTAssertFalse(KnownSources(limits: TlsAuthLimits(), clock: clock).isKnown(ipv4(72)))
        let api = Mirror(reflecting: known).children.map { $0.label ?? "" }
        XCTAssertFalse(api.contains(where: { $0.lowercased().contains("persist") || $0.lowercased().contains("store") || $0.lowercased().contains("file") }))
    }

    func testClaimingAKnownIdentityGrantsNothingToAnAddress() {
        let (_, known, budget, _) = make()
        // The budget never looks at a claimed device id: an address is known only after markAuthenticated.
        XCTAssertFalse(known.isKnown(ipv4(66)))
        let permits = (0..<6).map { _ in budget.reserve(ipv4(66)) }
        XCTAssertEqual(permits.compactMap { $0 }.count, 5, "an unauthenticated address keeps the unknown limit")
    }

    // MARK: global budget and the reserved slice

    func testGlobalBudgetExhaustionAndTheReservedSliceOnlyForKnownSources() {
        let (_, known, budget, _) = make()
        known.markAuthenticated(ipv4(1))
        // Unknown sources together may use G - R = 10 of the 20 global charges (5 per source).
        var held: [SigningPermit] = []
        for last in [10, 11] as [UInt8] { for _ in 0..<5 { held.append(budget.reserve(ipv4(last))!) } }
        XCTAssertNil(budget.reserve(ipv4(12)), "unknown sources cannot touch the reserved slice")
        // A known source still has the reserved 10.
        for _ in 0..<10 { held.append(budget.reserve(ipv4(1))!) }
        XCTAssertNil(budget.reserve(ipv4(1)), "the global budget of 20 is exhausted")
        XCTAssertNil(budget.reserve(ipv4(2)))
    }

    func testTwoFloodingSourcesCannotBlockAKnownPeer() {                // the P9 round 1 scenario
        let (_, known, budget, _) = make()
        known.markAuthenticated(ipv4(72))
        for flooder in [200, 201, 202, 203] as [UInt8] { for _ in 0..<5 { _ = budget.reserve(ipv4(flooder)) } }
        XCTAssertNotNil(budget.reserve(ipv4(72)), "the known peer keeps a reserved slot")
    }

    func testAnUnknownLegitimateDeviceDuringAFloodSucceedsOnlyWhileTheUnknownShareHasRoom() {
        let (_, _, budget, _) = make()
        for flooder in [200, 201] as [UInt8] { for _ in 0..<5 { _ = budget.reserve(ipv4(flooder)) } }   // unknown share (10) is used up
        XCTAssertNil(budget.reserve(ipv4(72)), "documented residual: a never-seen device competes with attackers for the unknown share")
    }

    // MARK: IPv6 keys

    func testUnknownIPv6SourcesInOneSlash64ShareOneBudget() {
        let (_, _, budget, _) = make()
        var granted = 0
        for host in 1...12 { if budget.reserve(ipv6(prefixLast: 0, host: UInt8(host))) != nil { granted += 1 } }
        XCTAssertEqual(granted, 5, "an attacker rotating addresses inside one /64 shares one unknown budget")
        XCTAssertNotNil(budget.reserve(ipv6(prefixLast: 1, host: 1)), "another /64 has its own budget")
    }

    func testKnownIPv6SourceIsKeyedByItsFullAddressAndIsNotBlockedByAFloodInTheSame64() {   // the P9 round 2 scenario
        let (_, known, budget, _) = make()
        let phone = ipv6(prefixLast: 0, host: 72)
        known.markAuthenticated(phone)
        for host in 100...120 { _ = budget.reserve(ipv6(prefixLast: 0, host: UInt8(host))) }
        XCTAssertNotNil(budget.reserve(phone), "keying by the /64 alone refused the real phone in P9; the known peer uses its own address key")
    }

    // MARK: admission before TLS

    func testAdmissionRefusesAnUnknownSourceAboveTwentyNewConnectionsPerWindow() {
        let (clock, _, _, admission) = make()
        var tickets: [AdmissionTicket] = []
        for _ in 0..<8 { if case .admit(let t) = admission.admit(ipv4(9)) { t.release() ; tickets.append(t) } }
        XCTAssertEqual(tickets.count, 8)
        for _ in 0..<12 { if case .admit(let t) = admission.admit(ipv4(9)) { t.release() } }
        XCTAssertEqual(admission.admit(ipv4(9)), .refuseBeforeTLS(.rate))
        clock.advance(10.1)
        if case .admit(let t) = admission.admit(ipv4(9)) { t.release() } else { XCTFail("the window moved on") }
    }

    func testPendingConnectionCapsPerSourceAndInTotal() {
        let (_, _, _, admission) = make()
        var held: [AdmissionTicket] = []
        for _ in 0..<8 { if case .admit(let t) = admission.admit(ipv4(9)) { held.append(t) } }
        XCTAssertEqual(admission.admit(ipv4(9)), .refuseBeforeTLS(.pendingPerSource))
        for last in 10...16 { for _ in 0..<8 { if case .admit(let t) = admission.admit(ipv4(UInt8(last))) { held.append(t) } } }
        XCTAssertEqual(held.count, 56)   // review L-1: unknown sources get maxPending - reservedPendingForKnown
        XCTAssertEqual(admission.admit(ipv4(30)), .refuseBeforeTLS(.pendingTotal))
        held[0].release()
        if case .admit = admission.admit(ipv4(30)) {} else { XCTFail("a released slot is reusable") }
    }

    /// Review L-1: a flood of unknown sources cannot keep a source that authenticated before out.
    func testAKnownSourceIsAdmittedWhileUnknownSourcesHoldTheirShare() {
        let (_, known, _, admission) = make()
        known.markAuthenticated(ipv4(72))
        for last in 10...20 { for _ in 0..<8 { _ = admission.admit(ipv4(UInt8(last))) } }
        XCTAssertEqual(admission.admit(ipv4(30)), .refuseBeforeTLS(.pendingTotal))
        if case .admit = admission.admit(ipv4(72)) {} else { XCTFail("the known source is admitted") }
    }

    /// Review L-2: sources seen once are forgotten after their window; the map does not grow with every new address.
    func testSourcesSeenOnceAreForgottenAfterTheirWindow() {
        let (clock, _, _, admission) = make()
        for i in 0..<600 { if case .admit(let t) = admission.admit(.ipv4([10, 0, UInt8(i / 256), UInt8(i % 256)])) { t.release() } }
        clock.advance(10.1)
        if case .admit(let t) = admission.admit(ipv4(1)) { t.release() }
        XCTAssertLessThanOrEqual(admission.rememberedSources, 2)
    }

    func testKnownSourceAdmissionLimitIsFiniteNotAnExemption() {
        let (_, known, _, admission) = make()
        known.markAuthenticated(ipv4(72))
        var admitted = 0
        for _ in 0..<60 { if case .admit(let t) = admission.admit(ipv4(72)) { admitted += 1; t.release() } }
        XCTAssertEqual(admitted, 40, "known sources get a finite 40 per window, not an unlimited privilege")
    }

    func testAdmissionAndBudgetUseTheSameSourceKey() {
        let l = TlsAuthLimits(), clock = FakeClock(), known = KnownSources(limits: l, clock: clock)
        let a = ipv6(prefixLast: 0, host: 1), b = ipv6(prefixLast: 0, host: 2)
        XCTAssertEqual(SourceKey.make(a, known: known), SourceKey.make(b, known: known))
        known.markAuthenticated(a)
        XCTAssertNotEqual(SourceKey.make(a, known: known), SourceKey.make(b, known: known))
        XCTAssertEqual(SourceKey.make(.ipv4([1, 2, 3, 4]), known: known), SourceKey.make(.ipv4([1, 2, 3, 4]), known: known))
    }

    func testIPChangeStartsUnknownAndTheOldAddressAgesOut() {
        let (clock, known, budget, _) = make()
        known.markAuthenticated(ipv4(72))
        XCTAssertEqual((0..<8).compactMap { _ in budget.reserve(ipv4(73)) }.count, 5, "the new address starts unknown")
        clock.advance(601)
        XCTAssertFalse(known.isKnown(ipv4(72)), "the old address loses its temporary state; nothing ties an identity to an address")
    }
}
