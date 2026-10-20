import XCTest
@testable import BridgeyMac

final class AttemptJournalTests: XCTestCase {
    private let phone = "25b15cab-416b-4bb5-add9-c1be5c7e085f"
    private let other = "fdc4c4d5-5ad4-4695-be87-fbc6a0c633e4"

    private final class MemoryShadowStore: ShadowStore {
        var values: [String: Data] = [:]
        func all() -> [String: Data] { values }
        func save(_ key: String, _ value: Data) throws { values[key] = value }
        func remove(_ key: String) throws { values.removeValue(forKey: key) }
    }

    private var wall: Int64 = 1_700_000_000_000
    private var mono: Int64 = 10_000

    private func shadow(limit: Int = attemptJournalLimit) -> RetryShadow {
        RetryShadow(
            store: MemoryShadowStore(),
            writes: DiagnosticWriteCounter(),
            diagnosticsTotal: { 0 },
            record: { _, _, _, _ in },
            now: { [unowned self] in self.wall },
            jitter: { 0 },
            mono: { [unowned self] in self.mono },
            journalLimit: limit
        )
    }

    private func attempts(_ s: RetryShadow, _ peer: String? = nil) -> [[String: Any]] {
        let id = String((peer ?? phone).prefix(8))
        let peers = s.report()["peers"] as? [[String: Any]] ?? []
        return peers.first { $0["peer"] as? String == id }?["recentAttempts"] as? [[String: Any]] ?? []
    }

    private func last(_ s: RetryShadow, _ peer: String? = nil) -> [String: Any] { attempts(s, peer).last ?? [:] }

    func testSuccessfulAttemptRecordsObservedStagesInOrder() {
        let s = shadow()
        let n = s.attemptStarted(phone, trigger: .backoff, endpointKind: "hostname", endpointIndex: 0, endpointCount: 1)
        mono += 40; s.attemptTransport(phone, attempt: n)
        s.attemptRoute(phone, attempt: n, route: AttemptRoute(type: "wifi", evidence: "connected_path", resolvedEndpoint: "ipv4_private"))
        mono += 60; s.attemptAuthenticated(phone, attempt: n, session: sessionPseudonym("session-1"))
        mono += 30; s.active(phone, attempt: n)
        let r = last(s)
        XCTAssertEqual(r["kind"] as? String, "actual")
        XCTAssertEqual(r["result"] as? String, "active")
        let stages = r["stages"] as? [String: Any]
        XCTAssertEqual(stages?["transportMs"] as? Int64, 40)
        XCTAssertEqual(stages?["authenticatedMs"] as? Int64, 100)
        XCTAssertEqual(stages?["activeMs"] as? Int64, 130)
        XCTAssertEqual(r["durationMs"] as? Int64, 130)
        let route = r["route"] as? [String: Any]
        XCTAssertEqual(route?["type"] as? String, "wifi")
        XCTAssertEqual(route?["resolvedEndpoint"] as? String, "ipv4_private")
        XCTAssertEqual(r["session"] as? String, sessionPseudonym("session-1"))
        XCTAssertEqual((r["network"] as? [String: Any])?["default"] as? String, "unknown")
    }

    func testFailedAttemptKeepsClassReasonAndDuration() {
        let s = shadow()
        let n = s.attemptStarted(phone, trigger: .backoff)
        mono += 8_000
        s.attemptFailed(phone, reason: .connectTimeout, identityMismatch: false, attempt: n)
        let r = last(s)
        XCTAssertEqual(r["result"] as? String, "failed")
        XCTAssertEqual(r["failure"] as? String, "unreachable")
        XCTAssertEqual(r["reason"] as? String, "connect_timeout")
        XCTAssertEqual(r["durationMs"] as? Int64, 8_000)
    }

    func testResultsAreCorrelatedAndTheFirstFinalResultWins() {
        let s = shadow()
        let first = s.attemptStarted(phone, trigger: .backoff)
        let second = s.attemptStarted(phone, trigger: .presence)
        s.active(phone, attempt: second)
        s.attemptFailed(phone, reason: .peerClosed, identityMismatch: false, attempt: first)
        s.attemptFailed(phone, reason: .connectTimeout, identityMismatch: false, attempt: second)
        let list = attempts(s)
        XCTAssertEqual(list[0]["result"] as? String, "failed")
        XCTAssertEqual(list[1]["result"] as? String, "active")
        XCTAssertNil(list[1]["failure"])
    }

    func testWithoutAnObservedOutcomeAnAttemptStaysPending() {
        let s = shadow()
        let n = s.attemptStarted(phone, trigger: .backoff)
        s.attemptTransport(phone, attempt: n)
        s.attemptAuthenticated(phone, attempt: n, session: nil)
        mono += 2_000
        XCTAssertEqual(last(s)["result"] as? String, "pending")
        XCTAssertEqual(last(s)["durationOpen"] as? Bool, true)
        s.attemptEnded(phone, attempt: n)
        XCTAssertEqual(last(s)["result"] as? String, "ended_without_traffic")
    }

    func testSupersededAttempt() {
        let s = shadow()
        let n = s.attemptStarted(phone, trigger: .presence)
        s.attemptSuperseded(phone, attempt: n)
        XCTAssertEqual(last(s)["result"] as? String, "superseded")
    }

    func testJournalKeepsTheLastFiftyPerPeerAndPeersAreSeparate() {
        let s = shadow()
        for _ in 0..<60 { s.attemptStarted(phone, trigger: .backoff) }
        let b = s.attemptStarted(other, trigger: .presence)
        s.attemptFailed(other, reason: .hostUnreachable, identityMismatch: false, attempt: b)
        let list = attempts(s)
        XCTAssertEqual(list.count, 50)
        XCTAssertEqual(list.first?["n"] as? Int, 11)
        XCTAssertEqual(list.last?["n"] as? Int, 60)
        XCTAssertEqual(attempts(s, other).count, 1)
        XCTAssertEqual(list.last?["result"] as? String, "pending")
    }

    func testMissingRouteIsUnknown() {
        let s = shadow()
        s.attemptStarted(phone, trigger: .user)
        let route = last(s)["route"] as? [String: Any]
        XCTAssertEqual(route?["type"] as? String, "unknown")
        XCTAssertEqual(route?["evidence"] as? String, "none")
        XCTAssertEqual(attemptRoute(nil, evidence: "connected_path"), AttemptRoute(type: "unknown", evidence: "none"))
    }

    func testPredictionsAreSeparateFromTheActualAttempt() {
        let s = shadow()
        for _ in 0..<6 {
            let n = s.attemptStarted(phone, trigger: .backoff)
            s.attemptFailed(phone, reason: .connectTimeout, identityMismatch: false, attempt: n)
        }
        let r = last(s)
        XCTAssertEqual(r["kind"] as? String, "actual")
        let predicted = r["predicted"] as? [String: Any]
        XCTAssertTrue((predicted?["note"] as? String ?? "").contains("not executed"))
        XCTAssertEqual(predicted?["l5"] as? String, "defer")
        XCTAssertEqual(predicted?["l10"] as? String, "allow")
    }

    func testExportContainsNoAddressesOrFullIDs() throws {
        let s = shadow()
        let n = s.attemptStarted(phone, trigger: .backoff, endpointKind: classifyEndpoint("Android_UYTJKWCN.local."))
        s.attemptRoute(phone, attempt: n, route: AttemptRoute(type: "wifi", evidence: "attempt_path", resolvedEndpoint: classifyEndpoint("192.168.0.39")))
        s.attemptFailed(phone, reason: .connectTimeout, identityMismatch: false, attempt: n)
        let json = String(data: try JSONSerialization.data(withJSONObject: s.report()), encoding: .utf8) ?? ""
        for value in ["192.168.0.39", "Android_UYTJKWCN", phone] { XCTAssertFalse(json.contains(value), value) }
        XCTAssertEqual(last(s)["endpoint"].flatMap { ($0 as? [String: Any])?["kind"] as? String }, "hostname")
    }

    // Route at timeout (the connect timed out without passing .waiting / .failed)

    func testTimeoutWithAnAvailablePathKeepsItsRouteAndTheFailure() {
        let s = shadow()
        let n = s.attemptStarted(phone, trigger: .backoff)
        mono += 8_000
        // Pairing.scheduleConnectionTimeout reads the path first, then ends the session.
        s.attemptRoute(phone, attempt: n, route: AttemptRoute(type: "wifi", evidence: "attempt_path", resolvedEndpoint: nil))
        s.attemptFailed(phone, reason: .connectTimeout, identityMismatch: false, attempt: n)
        let r = last(s)
        XCTAssertEqual((r["route"] as? [String: Any])?["type"] as? String, "wifi")
        XCTAssertEqual((r["route"] as? [String: Any])?["evidence"] as? String, "attempt_path")
        XCTAssertEqual(r["result"] as? String, "failed")
        XCTAssertEqual(r["reason"] as? String, "connect_timeout")
    }

    func testTimeoutWithoutAPathStaysUnknownOrNoPath() {
        let s = shadow()
        let n = s.attemptStarted(phone, trigger: .backoff)
        s.attemptRoute(phone, attempt: n, route: attemptRoute(nil, evidence: "attempt_path"))
        s.attemptFailed(phone, reason: .connectTimeout, identityMismatch: false, attempt: n)
        XCTAssertEqual((last(s)["route"] as? [String: Any])?["type"] as? String, "unknown")
        let m = s.attemptStarted(phone, trigger: .backoff)
        s.attemptRoute(phone, attempt: m, route: AttemptRoute(type: routeType(satisfied: false, wifi: false, wired: false, cellular: false, loopback: false, other: false), evidence: "attempt_path"))
        XCTAssertEqual((last(s)["route"] as? [String: Any])?["type"] as? String, "no_path")
    }

    func testRouteAfterTheFinalResultOnlySupplementsIt() {
        let s = shadow()
        let n = s.attemptStarted(phone, trigger: .backoff)
        s.attemptRoute(phone, attempt: n, route: AttemptRoute(type: "wifi", evidence: "attempt_path"))
        s.attemptFailed(phone, reason: .connectTimeout, identityMismatch: false, attempt: n)
        s.attemptRoute(phone, attempt: n, route: AttemptRoute(type: "no_path", evidence: "attempt_path"))
        s.attemptRoute(phone, attempt: n, route: attemptRoute(nil, evidence: "attempt_path"))
        s.active(phone, attempt: n)
        let r = last(s)
        XCTAssertEqual((r["route"] as? [String: Any])?["type"] as? String, "wifi")
        XCTAssertEqual(r["result"] as? String, "failed")
        XCTAssertTrue(routeShouldReplace(AttemptRoute(type: "wifi", evidence: "attempt_path"), AttemptRoute(type: "ethernet", evidence: "connected_path")))
        XCTAssertFalse(routeShouldReplace(AttemptRoute(type: "wifi", evidence: "attempt_path"), AttemptRoute(type: "cellular", evidence: "attempt_path")))
    }

    func testEndpointsAreClassifiedFromTheirLiteralOnly() {
        XCTAssertEqual(classifyEndpoint("192.168.0.221"), "ipv4_private")
        XCTAssertEqual(classifyEndpoint("172.40.0.1"), "ipv4_other")
        XCTAssertEqual(classifyEndpoint("100.70.1.1"), "ipv4_cgnat")
        XCTAssertEqual(classifyEndpoint("169.254.3.4"), "ipv4_link_local")
        XCTAssertEqual(classifyEndpoint("fe80::1%en0"), "ipv6_link_local")
        XCTAssertEqual(classifyEndpoint("fd12::5"), "ipv6_ula")
        XCTAssertEqual(classifyEndpoint("2a02:8308::1"), "ipv6_other")
        XCTAssertEqual(classifyEndpoint("Android_UYTJKWCN.local."), "hostname")
        XCTAssertEqual(classifyEndpoint("999.1.1.1"), "hostname")
        XCTAssertEqual(classifyEndpoint(nil), "unknown")
    }

    func testRouteTypeNeedsExactlyOneInterfaceKindOtherwiseUnknown() {
        XCTAssertEqual(routeType(satisfied: true, wifi: true, wired: false, cellular: false, loopback: false, other: false), "wifi")
        XCTAssertEqual(routeType(satisfied: true, wifi: false, wired: true, cellular: false, loopback: false, other: false), "ethernet")
        XCTAssertEqual(routeType(satisfied: true, wifi: true, wired: true, cellular: false, loopback: false, other: false), "unknown")
        XCTAssertEqual(routeType(satisfied: true, wifi: false, wired: false, cellular: false, loopback: false, other: false), "unknown")
        XCTAssertEqual(routeType(satisfied: false, wifi: true, wired: false, cellular: false, loopback: false, other: false), "no_path")
    }

    func testSessionPseudonymMatchesAndroidAndHidesTheID() {
        let p = sessionPseudonym("3f9c2b6e-1111-2222-3333-444455556666")
        XCTAssertEqual(p?.count, 8)
        XCTAssertEqual(p, sessionPseudonym("3f9c2b6e-1111-2222-3333-444455556666"))
        XCTAssertFalse(p?.hasPrefix("3f9c2b6e") ?? true)
        // Same SHA-256 prefix as Android's sessionPseudonym("session-1").
        XCTAssertEqual(sessionPseudonym("session-1"), "\(SHA256Prefix.sessionOne)")
        XCTAssertNil(sessionPseudonym(nil))
    }
}

/// Known SHA-256 prefix of "session-1", shared with the Android test to prove cross-platform pseudonyms match.
private enum SHA256Prefix { static let sessionOne = "84097828" }
