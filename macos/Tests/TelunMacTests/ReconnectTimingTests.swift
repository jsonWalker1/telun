import XCTest
@testable import TelunMac

final class ReconnectTimingTests: XCTestCase {
    func testTheBackoffDoublesAndStopsAtThirtySeconds() {
        XCTAssertEqual((0...6).map(reconnectDelay), [1, 2, 4, 8, 16, 30, 30])
        XCTAssertEqual(reconnectDelay(attempt: -3), 1)
        XCTAssertEqual(reconnectDelay(attempt: .max), 30)
    }

    func testAHeartbeatTimeoutIsRetriedButAPlainLocalCloseIsNot() {
        let local = TlsAttemptEnd.of(.localClose)
        XCTAssertTrue(shouldRetryEndedSession(end: local, closeReason: .heartbeat))
        XCTAssertFalse(shouldRetryEndedSession(end: local, closeReason: nil))
        XCTAssertTrue(shouldRetryEndedSession(end: TlsAttemptEnd.of(TlsEnd.peerClosed), closeReason: nil))
        XCTAssertFalse(shouldRetryEndedSession(end: TlsAttemptEnd.of(TlsEnd.revoked), closeReason: nil))
        XCTAssertGreaterThan(dialDeadline, 5) // longer than the TCP connect timeout
    }

    func testAGatewayIsACandidateOnlyWhenDiscoveryHasNothing() {
        let found = reconnectCandidates(discovered: [("phone.local", 42458)], last: ("192.168.0.72", 42458), gateways: ["10.211.63.10"], port: 42458)
        XCTAssertEqual(found.map(\.host), ["phone.local"])
        let hotspot = reconnectCandidates(discovered: [], last: ("192.168.0.72", 42458), gateways: ["10.211.63.10", "192.168.0.72"], port: 42458)
        XCTAssertEqual(hotspot.map(\.host), ["192.168.0.72", "10.211.63.10"])
        XCTAssertEqual(hotspot.map(\.port), [42458, 42458])
        XCTAssertTrue(reconnectCandidates(discovered: [], last: nil, gateways: [], port: 42458).isEmpty)
    }

    func testHeartbeatsAreOnlyDueFromPeersThatAgreedToThem() {
        let now = Date(timeIntervalSince1970: 100)
        XCTAssertFalse(heartbeatExpired(supported: false, lastReceivedAt: .distantPast, now: now))
        XCTAssertFalse(heartbeatExpired(supported: true, lastReceivedAt: Date(timeIntervalSince1970: 80), now: now))
        XCTAssertTrue(heartbeatExpired(supported: true, lastReceivedAt: Date(timeIntervalSince1970: 70), now: now))
        XCTAssertTrue(heartbeatExpired(supported: true, lastReceivedAt: Date(timeIntervalSince1970: 69), now: now))
    }

    func testOnlyAFailedOwnDialThatWillBeRetriedRefreshesTheEndpoint() {
        XCTAssertTrue(shouldRefreshEndpoint(scheduleReconnect: true, initiatedLocally: true, transportReady: false))
        XCTAssertFalse(shouldRefreshEndpoint(scheduleReconnect: false, initiatedLocally: true, transportReady: false))
        XCTAssertFalse(shouldRefreshEndpoint(scheduleReconnect: true, initiatedLocally: false, transportReady: false))
        XCTAssertFalse(shouldRefreshEndpoint(scheduleReconnect: true, initiatedLocally: true, transportReady: true))
    }

    func testTheFallbackGraceOutlastsTheNormalDialer() {
        XCTAssertEqual(peerDialsFallbackGrace, 35)
    }

    func testAPeerIsArmedOnceUntilItsTimerFires() {
        var timers: [() -> Void] = []
        var fired: [String] = []
        let fallback = PeerDialsFallback(grace: 1) { _, work in timers.append(work) }
        XCTAssertEqual(fallback.arm(["b", "a"], fire: { fired.append($0) }), ["a", "b"])
        XCTAssertEqual(fallback.arm(["a", "c"], fire: { fired.append($0) }), ["c"], "a is already waiting")
        XCTAssertTrue(fallback.isPending("a"))
        timers.forEach { $0() }
        XCTAssertEqual(fired.sorted(), ["a", "b", "c"])
        XCTAssertFalse(fallback.isPending("a"))
        XCTAssertEqual(fallback.arm(["a"], fire: { fired.append($0) }), ["a"], "it can be armed again after firing")
    }

    func testTheTimerUsesTheGrace() {
        var delays: [TimeInterval] = []
        _ = PeerDialsFallback(grace: 12) { delay, _ in delays.append(delay) }.arm(["x"], fire: { _ in })
        XCTAssertEqual(delays, [12])
    }
}
