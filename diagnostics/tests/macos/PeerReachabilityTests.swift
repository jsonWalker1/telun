import XCTest
@testable import BridgeyMac

/// P2: a read-only view of a peer across TCP, BLE, discovery and proven feature freshness.
final class PeerReachabilityTests: XCTestCase {
    private let phone = "25b15cab-0000-4000-8000-000000000001"
    private let otherPhone = "ff185f1a-0000-4000-8000-000000000002"
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func inputs(
        _ id: String? = nil,
        tcp: PeerConnectionState = .offline,
        lastReceivedAgo: TimeInterval? = nil,
        link: LinkOutageTracker.PeerLink? = nil,
        bleRunning: Bool = true,
        bluetoothOn: Bool? = true,
        bleLink: BleLinkStatus? = nil,
        presence: PeerPresence? = nil,
        capabilities: Bool = false,
        resync: Set<String> = [],
        android: Bool = true,
        heartbeat: Bool = true
    ) -> PeerReachabilityBuilder.Inputs {
        PeerReachabilityBuilder.Inputs(
            deviceID: id ?? phone, tcpState: tcp, tcpLastReceivedAt: lastReceivedAgo.map { now.addingTimeInterval(-$0) },
            tcpHeartbeatSupported: heartbeat, link: link, bleRunning: bleRunning, bluetoothOn: bluetoothOn, bleLink: bleLink, presence: presence,
            capabilitiesReceived: capabilities, resyncVerified: resync, peerIsAndroid: android, preferred: false, active: false
        )
    }

    private func bleLink(authenticatedAgo: TimeInterval = 60, lastReceivedAgo: TimeInterval = 2) -> BleLinkStatus {
        BleLinkStatus(session: "a73941af", authenticatedAt: now.addingTimeInterval(-authenticatedAgo), lastReceivedAt: now.addingTimeInterval(-lastReceivedAgo))
    }

    func testTcpConnectedAndBleDisconnected() {
        let r = PeerReachabilityBuilder.build(inputs(tcp: .connected, lastReceivedAgo: 3, capabilities: true, resync: ["media"]), now: now)
        XCTAssertEqual(r.tcp.state, "connected")
        XCTAssertEqual(r.tcp.liveness, .current)
        XCTAssertEqual(r.tcp.lastReceivedAgeMs, 3_000)
        XCTAssertEqual(r.ble, .noLink)
        XCTAssertEqual(r.authenticatedPath, .tcp)
        XCTAssertEqual(r.reachable, "reachable")
        XCTAssertEqual(r.features, ["features": .verified, "media": .verified, "notifications": .notReceived])
    }

    func testTcpDisconnectedAndBleAuthenticated() {
        let outage = LinkOutageTracker.PeerLink(lastDisconnect: (.heartbeat, 500), lastConnect: nil,
                                                open: OutageSummary(startedAtMs: 500, reason: .heartbeat, attempts: 4, lastResult: .connectTimeout, endedAtMs: nil, resolution: .open))
        let r = PeerReachabilityBuilder.build(inputs(tcp: .offline, link: outage, bleLink: bleLink()), now: now)
        XCTAssertEqual(r.authenticatedPath, .ble)
        XCTAssertEqual(r.reachable, "reachable")
        XCTAssertEqual(r.ble, .authenticated(session: "a73941af", ageMs: 60_000, lastReceivedAgeMs: 2_000, liveness: .current))
        XCTAssertNil(r.tcp.liveness, "no session: no TCP liveness")
        XCTAssertEqual(r.tcp.lastDisconnectReason, "heartbeat")
        XCTAssertEqual(r.tcp.openOutageAttempts, 4)
        XCTAssertEqual(r.features["media"], .unknown, "feature freshness is TCP-session evidence; none without a session")
    }

    func testBothDisconnectedIsUnknownNotUnreachable() {
        let r = PeerReachabilityBuilder.build(inputs(tcp: .offline), now: now)
        XCTAssertEqual(r.authenticatedPath, AuthenticatedPath.none)
        XCTAssertEqual(r.reachable, "unknown")
        XCTAssertEqual(r.presence, .notDiscovered)
        XCTAssertTrue(r.features.values.allSatisfy { $0 == .unknown })
    }

    func testUnknownAndMissingDataStayUnknownOrDisabled() {
        XCTAssertEqual(PeerReachabilityBuilder.build(inputs(bleRunning: false), now: now).ble, .disabled)
        XCTAssertEqual(PeerReachabilityBuilder.build(inputs(bluetoothOn: nil), now: now).ble, .unknown, "radio state not known yet")
        XCTAssertEqual(PeerReachabilityBuilder.build(inputs(bluetoothOn: false), now: now).ble, .unavailable)
        let connectedNoTimestamp = PeerReachabilityBuilder.build(inputs(tcp: .connected, lastReceivedAgo: nil), now: now)
        XCTAssertNil(connectedNoTimestamp.tcp.liveness)
        XCTAssertNil(connectedNoTimestamp.tcp.lastReceivedAgeMs)
        // Without heartbeat support the Mac never expires the session: liveness is not inferred.
        XCTAssertNil(PeerReachabilityBuilder.build(inputs(tcp: .connected, lastReceivedAgo: 300, heartbeat: false), now: now).tcp.liveness)
        // A Mac peer never sends notifications / Media Continuity state: those are not listed at all.
        XCTAssertEqual(PeerReachabilityBuilder.build(inputs(tcp: .connected, android: false), now: now).features.keys.sorted(), ["features"])
    }

    func testStaleLinksAreReportedAsStaleNotAsConnectedOrLost() {
        let r = PeerReachabilityBuilder.build(inputs(tcp: .connected, lastReceivedAgo: 31, bleLink: bleLink(lastReceivedAgo: 16)), now: now)
        XCTAssertEqual(r.tcp.liveness, .stale)
        XCTAssertEqual(r.tcp.state, "connected", "the session manager decides when a session is lost, not this view")
        guard case let .authenticated(_, _, _, liveness) = r.ble else { return XCTFail("expected authenticated") }
        XCTAssertEqual(liveness, .stale)
        XCTAssertEqual(r.authenticatedPath, .both)
    }

    func testStateChangesGiveOneConsistentResultEachTime() {
        let steps: [(PeerReachabilityBuilder.Inputs, AuthenticatedPath)] = [
            (inputs(tcp: .connecting), .none),
            (inputs(tcp: .verifying), .none),
            (inputs(tcp: .connected, lastReceivedAgo: 1), .tcp),
            (inputs(tcp: .connected, lastReceivedAgo: 1, bleLink: bleLink()), .both),
            (inputs(tcp: .offline, bleLink: bleLink()), .ble),
            (inputs(tcp: .offline), .none),
        ]
        for (input, path) in steps {
            let first = PeerReachabilityBuilder.build(input, now: now)
            XCTAssertEqual(first, PeerReachabilityBuilder.build(input, now: now), "deterministic")
            XCTAssertEqual(first.authenticatedPath, path)
        }
    }

    func testMediaStateAppliedOverTheCurrentBleLinkIsEvidenceOnlyWithoutASession() {
        var input = inputs(tcp: .offline, bleLink: bleLink())
        XCTAssertEqual(PeerReachabilityBuilder.build(input, now: now).features["media"], .unknown, "link up, no state applied yet")
        input.bleMediaVerified = true
        XCTAssertEqual(PeerReachabilityBuilder.build(input, now: now).features["media"], .verified)
        XCTAssertEqual(PeerReachabilityBuilder.build(input, now: now).features["notifications"], .unknown, "notifications never travel over BLE")
        var connected = inputs(tcp: .connected, lastReceivedAgo: 1, bleLink: bleLink())
        connected.bleMediaVerified = true
        XCTAssertEqual(PeerReachabilityBuilder.build(connected, now: now).features["media"], .notReceived, "with a session, only that session's evidence counts")
    }

    func testPeersDoNotInfluenceEachOther() {
        let a = PeerReachabilityBuilder.build(inputs(phone, tcp: .connected, lastReceivedAgo: 1, bleLink: bleLink()), now: now)
        let b = PeerReachabilityBuilder.build(inputs(otherPhone, tcp: .offline), now: now)
        XCTAssertEqual(a.authenticatedPath, .both)
        XCTAssertEqual(b.authenticatedPath, AuthenticatedPath.none)
        XCTAssertEqual(b.ble, .noLink)
    }

    func testPresenceIsAHintWithKindsOnly() {
        let presence = PeerPresence(deviceID: phone, name: "Phone", platform: "android", deviceType: "phone", protocolVersion: 1,
                                    endpoints: [PeerEndpoint(serviceName: "s", host: "Android_ABCD.local.", port: 42458)])
        let r = PeerReachabilityBuilder.build(inputs(presence: presence), now: now)
        XCTAssertEqual(r.presence, .discovered(endpointCount: 1, endpointKinds: "hostname"))
        XCTAssertEqual(r.reachable, "unknown", "discovered is not reachable")
        XCTAssertFalse("\(r.json())".contains("ABCD"), "no hostnames in the export")
    }
}
