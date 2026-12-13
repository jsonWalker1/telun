import XCTest
@testable import TelunTlsAuth

final class PlannerTests: XCTestCase {
    private final class FixedJitter: JitterSource { var value = 0.0; func nextUnit() -> Double { value } }
    private func make() -> (DefaultReconnectPlanner, FakeClock, FixedJitter) {
        let clock = FakeClock(), jitter = FixedJitter()
        return (DefaultReconnectPlanner(clock: clock, jitter: jitter), clock, jitter)
    }
    private let endpointA = Endpoint(address: .ipv4([192, 168, 0, 1]), port: 42900)

    // CR-2: an unavailable store is retried with the existing backoff, forever, and is never a key failure.
    func testStoreUnavailableIsRetriedWithBackoffAndNeverStops() {
        let (planner, _, jitter) = make(); jitter.value = 0
        for (attempt, base) in [(0, 1.0), (1, 2), (2, 4), (5, 30), (40, 30)] as [(Int, Double)] {
            guard case .retry(let delay) = planner.next(after: .transient(.storeUnavailable), attempt: attempt) else { return XCTFail("attempt \(attempt)") }
            XCTAssertEqual(delay, base, accuracy: 1e-9)
        }
        for attempt in 0..<200 { guard case .retry = planner.next(after: .transient(.storeUnavailable), attempt: attempt) else { return XCTFail("failure \(attempt + 1) stopped") } }
    }

    func testStoreUnavailableDoesNotCountAsAKeyFailure() {
        let (planner, _, _) = make()
        for attempt in 0..<20 { _ = planner.next(after: .transient(.storeUnavailable), attempt: attempt) }
        for attempt in 0..<4 { guard case .retry = planner.next(after: .transient(.keyTemporarilyUnavailable), attempt: attempt) else { return XCTFail("key failure \(attempt + 1) stopped early") } }
        XCTAssertEqual(planner.next(after: .transient(.keyTemporarilyUnavailable), attempt: 4), .stop)
    }

    func testTransientFailuresRetryWithTheExistingBackoffAndBoundedJitter() {
        let (planner, _, jitter) = make()
        for (attempt, base) in [(0, 1.0), (1, 2), (2, 4), (3, 8), (4, 16), (5, 30), (12, 30), (40, 30)] as [(Int, Double)] {
            for unit in [0.0, 0.5, 1.0] {
                jitter.value = unit
                guard case .retry(let delay) = planner.next(after: .transient(.network), attempt: attempt) else { return XCTFail() }
                XCTAssertGreaterThanOrEqual(delay, base); XCTAssertLessThanOrEqual(delay, base * 1.25 + 1e-9)
            }
        }
    }

    func testABadSignatureNeverCreatesAPermanentStateAndOnlyBlocksThatEndpoint() {
        let (planner, clock, _) = make()
        XCTAssertEqual(planner.next(after: .endpointRefused(endpointA), attempt: 0), .tryOtherEndpoint)
        XCTAssertTrue(planner.isBlocked(endpointA))
        XCTAssertFalse(planner.isBlocked(Endpoint(address: .ipv4([192, 168, 0, 2]), port: 42900)), "other addresses of the same peer stay available")
        clock.advance(61)
        XCTAssertFalse(planner.isBlocked(endpointA), "the block ages out: no forged answer can park a peer forever")
        XCTAssertNotEqual(planner.next(after: .endpointRefused(endpointA), attempt: 5), .stop)
    }

    func testPermanentOnlyFromLocalFacts() {
        let (planner, _, _) = make()
        for failure in [TlsAuthFailure.permanent(.noPin), .permanent(.forgotten), .permanent(.revocationPending)] { XCTAssertEqual(planner.next(after: failure, attempt: 0), .stop) }
        XCTAssertNotEqual(planner.next(after: .transient(.acceptorClosedSilently), attempt: 0), .stop, "a silent close is never a permanent state")
    }

    func testUserInteractionRequiredWaitsForAKeyStateChangeInsteadOfRetrying() {
        let (planner, _, _) = make()
        XCTAssertEqual(planner.next(after: .keyNeedsUserInteraction, attempt: 0), .waitForKeyStateChange)
        XCTAssertEqual(planner.next(after: .keyNeedsUserInteraction, attempt: 9), .waitForKeyStateChange)
    }

    func testConsecutiveKeyFailuresStopTheRetriesUntilTheKeyStateChanges() {
        let (planner, _, _) = make()
        for i in 0..<4 { if case .retry = planner.next(after: .transient(.keyTemporarilyUnavailable), attempt: i) {} else { XCTFail("failure \(i + 1) is still retried") } }
        XCTAssertEqual(planner.next(after: .transient(.keyTemporarilyUnavailable), attempt: 4), .stop, "the fifth consecutive key failure stops the signing requests")
        XCTAssertEqual(planner.next(after: .transient(.keyTemporarilyUnavailable), attempt: 5), .stop)
        planner.keyStateChanged()
        if case .retry = planner.next(after: .transient(.keyTemporarilyUnavailable), attempt: 0) {} else { XCTFail("keyStateChanged re-arms the planner") }
    }

    func testPermanentKeyFailureStopsAndAnAuthenticationResetsTheCounters() {
        let (planner, _, _) = make()
        XCTAssertEqual(planner.next(after: .keyFailed(.keyInvalidated), attempt: 0), .stop)
        planner.keyStateChanged()
        for i in 0..<3 { _ = planner.next(after: .transient(.keyTemporarilyUnavailable), attempt: i) }
        planner.authenticated(peer: "mac-0001")                 // the backoff and the key failure counter reset ONLY here
        for i in 0..<4 { if case .retry = planner.next(after: .transient(.keyTemporarilyUnavailable), attempt: i) {} else { XCTFail() } }
    }

    func testTheBackoffIsNotResetByATcpConnectOrByATransientFailure() {
        let (planner, _, _) = make()
        guard case .retry(let first) = planner.next(after: .transient(.network), attempt: 6) else { return XCTFail() }
        XCTAssertGreaterThanOrEqual(first, 30, "the delay depends only on the attempt counter owned by the caller; only authenticated(peer:) resets it")
    }

    func testARogueListenerThenTheRealAcceptorStillConnects() {
        let (planner, _, _) = make()
        let rogue = Endpoint(address: .ipv4([192, 168, 0, 99]), port: 42900), real = Endpoint(address: .ipv4([192, 168, 0, 221]), port: 42900)
        XCTAssertEqual(planner.next(after: .endpointRefused(rogue), attempt: 0), .tryOtherEndpoint)
        XCTAssertTrue(planner.isBlocked(rogue)); XCTAssertFalse(planner.isBlocked(real))
    }
}

/// Stale and duplicate events must not re-arm retries incorrectly (the planner holds the key state, never the callers).
final class PlannerStaleEventTests: XCTestCase {
    private final class ZeroJitter: JitterSource { func nextUnit() -> Double { 0 } }
    private func make() -> DefaultReconnectPlanner { DefaultReconnectPlanner(clock: FakeClock(), jitter: ZeroJitter()) }
    private let keyFailure = TlsAuthFailure.transient(.keyTemporarilyUnavailable)

    func testALateKeyFailureAfterUserInteractionWasRequiredDoesNotResumeRetries() {
        let planner = make()
        XCTAssertEqual(planner.next(after: .keyNeedsUserInteraction, attempt: 0), .waitForKeyStateChange)
        // Results of attempts that were already in flight arrive afterwards.
        XCTAssertEqual(planner.next(after: keyFailure, attempt: 1), .waitForKeyStateChange)
        XCTAssertEqual(planner.next(after: .keyNeedsUserInteraction, attempt: 2), .waitForKeyStateChange)
        planner.keyStateChanged()
        if case .retry = planner.next(after: keyFailure, attempt: 0) {} else { XCTFail("a real key state change re-arms the planner") }
    }

    func testStaleFailuresAfterTheCapDoNotCountAndDuplicateKeyStateChangesGiveOneRearmOnly() {
        let planner = make()
        for i in 0..<4 { if case .retry = planner.next(after: keyFailure, attempt: i) {} else { XCTFail() } }
        XCTAssertEqual(planner.next(after: keyFailure, attempt: 4), .stop)
        for i in 5..<20 { XCTAssertEqual(planner.next(after: keyFailure, attempt: i), .stop, "stale results stay stopped") }
        planner.keyStateChanged(); planner.keyStateChanged(); planner.keyStateChanged()          // duplicate unlock notifications
        var retries = 0
        for i in 0..<10 { if case .retry = planner.next(after: keyFailure, attempt: i) { retries += 1 } }
        XCTAssertEqual(retries, 4, "three duplicate events re-arm exactly once: four retries, then the cap stops again")
    }

    func testAPermanentKeyFailureStaysStoppedForLateEventsUntilTheKeyStateChanges() {
        let planner = make()
        XCTAssertEqual(planner.next(after: .keyFailed(.keyInvalidated), attempt: 0), .stop)
        XCTAssertEqual(planner.next(after: keyFailure, attempt: 1), .stop)
        planner.keyStateChanged()
        if case .retry = planner.next(after: keyFailure, attempt: 0) {} else { XCTFail() }
    }

    func testFailuresThatAreNotAboutTheKeyAreNotBlockedByTheKeyState() {
        let planner = make()
        XCTAssertEqual(planner.next(after: .keyNeedsUserInteraction, attempt: 0), .waitForKeyStateChange)
        if case .retry = planner.next(after: .transient(.network), attempt: 0) {} else { XCTFail("a network failure is a network failure; only key results are held back") }
        XCTAssertEqual(planner.next(after: .permanent(.noPin), attempt: 0), .stop)
    }

    func testAnAuthenticationProvesTheKeyWorksAndReArms() {
        let planner = make()
        _ = planner.next(after: .keyNeedsUserInteraction, attempt: 0)
        planner.authenticated(peer: "mac-0001")
        if case .retry = planner.next(after: keyFailure, attempt: 0) {} else { XCTFail() }
    }
}
