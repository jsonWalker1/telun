import XCTest
@testable import BridgeyMac

final class RetryShadowTests: XCTestCase {
    private let l5 = RetryPolicyConfig(burstLimit: 5)
    private let l10 = RetryPolicyConfig(burstLimit: 10)
    private let phone = "25b15cab-416b-4bb5-add9-c1be5c7e085f"

    private final class MemoryShadowStore: ShadowStore {
        struct Unavailable: Error {}
        var values: [String: Data] = [:]
        var failing = false
        func all() -> [String: Data] { failing ? [:] : values }
        func save(_ key: String, _ value: Data) throws { if failing { throw Unavailable() }; values[key] = value }
        func remove(_ key: String) throws { if failing { throw Unavailable() }; values.removeValue(forKey: key) }
    }

    private var clock: Int64 = 1_000_000
    private var recorded: [String] = []

    private func shadow(_ store: ShadowStore = MemoryShadowStore()) -> RetryShadow {
        RetryShadow(
            store: store,
            writes: DiagnosticWriteCounter(),
            diagnosticsTotal: { [unowned self] in Int64(self.recorded.count) },
            record: { [unowned self] event, _, _, _ in self.recorded.append(event) },
            now: { [unowned self] in self.clock },
            jitter: { 0 }
        )
    }

    private func steps(_ config: RetryPolicyConfig, _ inputs: [RetryInput], from start: ShadowPeerState = ShadowPeerState(), at nowMs: Int64 = 0) -> ShadowPeerState {
        inputs.reduce(start) { ShadowRetryPolicy.step(config, $0, $1, nowMs: nowMs, jitter: 0).state }
    }

    private func failures(_ n: Int, _ failureClass: RetryFailureClass = .unreachable) -> [RetryInput] {
        (0..<n).flatMap { _ in [RetryInput.attemptStarted(.backoff), .attemptFailed(failureClass)] }
    }

    private func peer(_ s: RetryShadow) -> [String: Any] { (s.report()["peers"] as? [[String: Any]])?.first ?? [:] }
    private func predicted(_ s: RetryShadow, _ name: String) -> [String: Any] {
        ((peer(s)["predicted"] as? [String: Any])?[name] as? [String: Any]) ?? [:]
    }

    // Pure policy

    func testConsecutiveFailuresDeferAfterTheBurstOfEachCandidate() {
        XCTAssertEqual(steps(l5, failures(4)).mode, .burst)
        XCTAssertEqual(steps(l5, failures(5)).mode, .deferred)
        XCTAssertEqual(steps(l10, failures(9)).mode, .burst)
        XCTAssertEqual(steps(l10, failures(10)).mode, .deferred)
    }

    func testDeferredAllowsOnlyProbesAndTheIntervalGrowsAfterAnHour() {
        let deferred = steps(l5, failures(5))
        XCTAssertEqual(deferred.nextProbeAtMs, 300_000)
        XCTAssertEqual(ShadowRetryPolicy.step(l5, deferred, .attemptStarted(.backoff), nowMs: 299_999, jitter: 0).verdict, .deny)
        let probe = ShadowRetryPolicy.step(l5, deferred, .attemptStarted(.backoff), nowMs: 300_000, jitter: 0)
        XCTAssertEqual(probe.verdict, .allow)
        XCTAssertEqual(probe.state.nextProbeAtMs, 600_000)
        var later = deferred
        later.nextProbeAtMs = 3_700_000
        XCTAssertEqual(ShadowRetryPolicy.step(l5, later, .attemptStarted(.backoff), nowMs: 3_700_000, jitter: 0).state.nextProbeAtMs, 4_600_000)
    }

    func testJitterComesFromTheCallerAndStaysWithinTwentyPercent() {
        let deferred = steps(l5, failures(5))
        XCTAssertEqual(ShadowRetryPolicy.probeInterval(l5, deferred, nowMs: 0, jitter: 1), 360_000)
        XCTAssertEqual(ShadowRetryPolicy.probeInterval(l5, deferred, nowMs: 0, jitter: -1), 240_000)
        XCTAssertEqual(ShadowRetryPolicy.probeInterval(l5, deferred, nowMs: 0, jitter: 7), 360_000)
    }

    func testRefusedUsesAShorterBurst() {
        XCTAssertEqual(l5.refusedBurst, 2)
        XCTAssertEqual(l10.refusedBurst, 5)
        XCTAssertEqual(steps(l5, failures(2, .refused)).mode, .deferred)
        XCTAssertEqual(steps(l10, failures(4, .refused)).mode, .burst)
    }

    func testConfirmedIdentityMismatchBlocksUntilTheUserAsks() {
        let blocked = steps(l5, failures(1, .identityMismatch))
        XCTAssertEqual(blocked.mode, .blocked)
        XCTAssertEqual(ShadowRetryPolicy.step(l5, blocked, .attemptStarted(.backoff), nowMs: 10, jitter: 0).verdict, .deny)
        XCTAssertEqual(ShadowRetryPolicy.step(l5, blocked, .event(.presence), nowMs: 10, jitter: 0).state.mode, .blocked)
        let user = ShadowRetryPolicy.step(l5, blocked, .attemptStarted(.user), nowMs: 10, jitter: 0)
        XCTAssertEqual(user.verdict, .allow)
        XCTAssertEqual(user.transition, .resumed)
    }

    func testUnclearAuthenticationNeverBlocks() {
        XCTAssertEqual(retryFailureClass(.authError, identityMismatch: false), .authUnclear)
        XCTAssertEqual(retryFailureClass(.authError, identityMismatch: true), .identityMismatch)
        XCTAssertEqual(retryFailureClass(.handshakeTimeout, identityMismatch: false), .authUnclear)
        XCTAssertEqual(steps(l5, failures(5, .authUnclear)).mode, .deferred)
    }

    func testProtocolErrorsDeferAfterThreeWithALongProbe() {
        let deferred = steps(l10, failures(3, .protocol))
        XCTAssertEqual(deferred.mode, .deferred)
        XCTAssertEqual(deferred.nextProbeAtMs, 30 * 60_000)
    }

    func testLocalFailuresDoNotCountAgainstThePeer() {
        XCTAssertEqual(steps(l5, failures(20, .local)), ShadowPeerState())
    }

    func testUserRequestDuringCooldownIsAllowedButRateLimited() {
        let deferred = steps(l5, failures(5))
        let first = ShadowRetryPolicy.step(l5, deferred, .attemptStarted(.user), nowMs: 1_000, jitter: 0)
        XCTAssertEqual(first.verdict, .allow)
        XCTAssertEqual(ShadowRetryPolicy.step(l5, first.state, .attemptStarted(.user), nowMs: 3_000, jitter: 0).verdict, .deny)
        XCTAssertEqual(ShadowRetryPolicy.step(l5, first.state, .attemptStarted(.user), nowMs: 6_000, jitter: 0).verdict, .allow)
    }

    func testSignificantEventResumesAMiniBurstAndEventBurstsAreCoalesced() {
        let deferred = steps(l10, failures(10))
        let resumed = ShadowRetryPolicy.step(l10, deferred, .event(.presence), nowMs: 1_000, jitter: 0)
        XCTAssertEqual(resumed.transition, .resumed)
        var again = resumed.state
        again.mode = .deferred
        XCTAssertEqual(ShadowRetryPolicy.step(l10, again, .event(.presence), nowMs: 20_000, jitter: 0).transition, .coalesced)
        XCTAssertEqual(steps(l10, failures(3), from: resumed.state, at: 2_000).mode, .deferred)
        XCTAssertEqual(steps(l10, failures(2), from: resumed.state, at: 2_000).mode, .burst)
    }

    func testOnlyAnActiveSessionResets() {
        let failing = steps(l5, failures(3))
        XCTAssertEqual(failing.failures, 3)
        let active = ShadowRetryPolicy.step(l5, failing, .active, nowMs: 0, jitter: 0)
        XCTAssertEqual(active.transition, .reset)
        XCTAssertEqual(active.state, ShadowPeerState())
        XCTAssertNil(ShadowRetryPolicy.step(l5, ShadowPeerState(), .active, nowMs: 0, jitter: 0).transition)
    }

    // Shadow evaluator

    func testRestartInDeferredRestoresTheStateAndGrantsOneAttemptOnly() {
        let store = MemoryShadowStore()
        let first = shadow(store)
        first.sessionLost(phone)
        for _ in 0..<10 { first.attemptStarted(phone, trigger: .backoff); first.attemptFailed(phone, reason: .connectTimeout, identityMismatch: false) }
        XCTAssertNotNil(store.values["l5.\(phone)"])
        XCTAssertNotNil(store.values["l10.\(phone)"])

        clock += 1_000
        let restarted = shadow(store)
        restarted.attemptStarted(phone, trigger: .appStart)
        restarted.attemptStarted(phone, trigger: .backoff)
        XCTAssertEqual(predicted(restarted, "l5")["mode"] as? String, "deferred")
        XCTAssertEqual(predicted(restarted, "l5")["wouldAllow"] as? Int, 1)
        XCTAssertEqual(predicted(restarted, "l5")["wouldDefer"] as? Int, 1)
    }

    func testRepeatedIdenticalFailuresRecordOnlyStateChanges() {
        let s = shadow()
        s.sessionLost(phone)
        for _ in 0..<200 { s.attemptStarted(phone, trigger: .backoff); s.attemptFailed(phone, reason: .connectTimeout, identityMismatch: false) }
        XCTAssertEqual(recorded, ["l5_deferred", "l10_deferred"])
        XCTAssertEqual((peer(s)["actual"] as? [String: Any])?["attempts"] as? Int, 200)
    }

    func testStorageFailuresAreCountedAndShadowKeepsWorking() {
        let store = MemoryShadowStore()
        store.failing = true
        let s = shadow(store)
        s.sessionLost(phone)
        for _ in 0..<6 { s.attemptStarted(phone, trigger: .backoff); s.attemptFailed(phone, reason: .connectTimeout, identityMismatch: false) }
        let totals = s.report()["totals"] as? [String: Any]
        XCTAssertGreaterThanOrEqual(totals?["shadowStoreFailures"] as? Int ?? 0, 2)
        XCTAssertEqual(predicted(s, "l5")["mode"] as? String, "deferred")
    }

    func testReportSeparatesActualFromPredicted() throws {
        let s = shadow()
        s.sessionLost(phone)
        for _ in 0..<12 { s.attemptStarted(phone, trigger: .backoff); s.attemptFailed(phone, reason: .hostUnreachable, identityMismatch: false) }
        clock += 60_000
        s.attemptStarted(phone, trigger: .presence)
        s.active(phone)
        let report = s.report()
        XCTAssertEqual(report["mode"] as? String, "shadow")
        let actual = try XCTUnwrap(peer(s)["actual"] as? [String: Any])
        XCTAssertEqual(actual["attempts"] as? Int, 13)
        XCTAssertEqual(actual["lastTimeToActiveMs"] as? Int64, 60_000)
        let l5 = predicted(s, "l5")
        XCTAssertEqual((l5["wouldAllow"] as? Int ?? 0) + (l5["wouldDefer"] as? Int ?? 0), 13)
        let json = String(data: try JSONSerialization.data(withJSONObject: report), encoding: .utf8) ?? ""
        XCTAssertFalse(json.contains(phone), "the full device id must not be exported")
    }

    func testShadowModeHasNoFeedbackIntoTheRealRetrySchedule() {
        func realSchedule(_ feed: (Int) -> Void) -> [TimeInterval] { (0..<40).map { feed($0); return reconnectDelay(attempt: $0) } }
        let without = realSchedule { _ in }
        let s = shadow()
        let with = realSchedule { _ in s.attemptStarted(phone, trigger: .backoff); s.attemptFailed(phone, reason: .connectTimeout, identityMismatch: false) }
        XCTAssertEqual(without, with)
    }

    /// SIMULATED (not measured): one hour with an unreachable phone, replaying today's macOS
    /// scheduleReconnect (reconnectDelay + 0.5 s mean jitter + 8 s connection timeout per attempt).
    func testSimulatedHourOfUnreachablePeer() {
        let s = shadow()
        clock = 0
        s.sessionLost(phone)
        var attempt = 0
        while clock < 3_600_000 {
            s.attemptStarted(phone, trigger: .backoff)
            clock += 8_000
            s.attemptFailed(phone, reason: .connectTimeout, identityMismatch: false)
            clock += Int64(reconnectDelay(attempt: attempt) * 1000) + 500
            attempt += 1
        }
        let actual = (peer(s)["actual"] as? [String: Any])?["attempts"] as? Int ?? 0
        let allow5 = predicted(s, "l5")["wouldAllow"] as? Int ?? 0
        let allow10 = predicted(s, "l10")["wouldAllow"] as? Int ?? 0
        print("SIMULATED 1h unreachable (macOS): actual=\(actual) l5=\(allow5) l10=\(allow10)")
        XCTAssertGreaterThan(actual, 80)
        XCTAssertTrue((15...20).contains(allow5))
        XCTAssertTrue((20...25).contains(allow10))
    }
}
