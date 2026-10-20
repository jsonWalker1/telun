import XCTest
@testable import BridgeyMac

final class ReconnectDiagnosticsTests: XCTestCase {
    private let low = "25b15cab-0000-4000-8000-000000000000"
    private let high = "ff185f1a-0000-4000-8000-000000000000"

    private func presence(_ id: String, _ hosts: String...) -> PeerPresence {
        PeerPresence(deviceID: id, name: "Peer", platform: "android", deviceType: nil, protocolVersion: 1,
                     endpoints: hosts.map { PeerEndpoint(serviceName: "svc", host: $0, port: 42458) })
    }

    /// A nil reason exactly when ReconnectPlanner dials the peer - over every combination of inputs.
    func testSkipReasonMirrorsThePlannerForEveryCombination() {
        let states: [PeerConnectionState] = [.offline, .connecting, .verifying, .connected]
        for local in [low, high] {
            let peer = local == low ? high : low
            for trusted in [true, false] { for state in states { for sessionBusy in [true, false] { for backoff in [true, false] {
                for p in [nil, presence(peer), presence(peer, "fe80::1")] {
                    if state != .offline && !sessionBusy { continue }
                    let planned = !ReconnectPlanner.discoveryDialTargets(
                        localDeviceID: local, trustedDeviceIDs: trusted ? [peer] : [], presence: p.map { [peer: $0] } ?? [:],
                        isBusy: { _ in sessionBusy || backoff }
                    ).isEmpty
                    let reason = reconnectSkipReason(localDeviceID: local, peerID: peer, trusted: trusted, state: state,
                                                     sessionBusy: sessionBusy, backoffPending: backoff, presence: p)
                    XCTAssertEqual(planned, reason == nil, "local=\(local) trusted=\(trusted) state=\(state) busy=\(sessionBusy) backoff=\(backoff) reason=\(String(describing: reason))")
                }
            } } } }
        }
    }

    func testReasonsAreSpecific() {
        XCTAssertEqual(reconnectSkipReason(localDeviceID: high, peerID: low, trusted: true, state: .offline, sessionBusy: false, backoffPending: false, presence: nil), "not_discovered")
        XCTAssertEqual(reconnectSkipReason(localDeviceID: high, peerID: low, trusted: true, state: .offline, sessionBusy: false, backoffPending: false, presence: presence(low, "192.168.0.39")), "peer_dials")
        XCTAssertEqual(reconnectSkipReason(localDeviceID: high, peerID: low, trusted: true, state: .offline, sessionBusy: false, backoffPending: true, presence: presence(low, "192.168.0.39")), "backoff_pending")
        XCTAssertEqual(reconnectSkipReason(localDeviceID: low, peerID: high, trusted: true, state: .offline, sessionBusy: false, backoffPending: false, presence: presence(high)), "no_endpoints")
    }

    func testAReasonIsRecordedOnceWhenItStartsAndAgainAfterADial() {
        let log = ReconnectDecisionLog()
        XCTAssertEqual(log.changes([high: "not_discovered"]).map(\.reason), ["not_discovered"])
        XCTAssertTrue(log.changes([high: "not_discovered"]).isEmpty)
        XCTAssertTrue(log.changes([high: String?.none]).isEmpty) // dialled
        XCTAssertEqual(log.changes([high: "not_discovered"]).map(\.reason), ["not_discovered"])
        XCTAssertTrue(log.changes([high: "connected"]).isEmpty)
        XCTAssertEqual(log.changes([high: "peer_dials"]).map(\.reason), ["peer_dials"])
    }

    func testPresenceIsTrackedForTrustedPeersOnlyAndWithoutAddresses() {
        let tracker = PresenceTracker()
        let stranger = "33333333-0000-4000-8000-000000000000"
        let first = tracker.update(trusted: [low], presence: [low: presence(low, "Android_AYYHWO9Q.local.", "fe80::1"), stranger: presence(stranger, "192.168.0.50")])
        XCTAssertEqual(first.map { [$0.peer, $0.event, $0.endpointKinds, "\($0.endpointCount)"] }, [[low, "peer_found", "hostname+ipv6_link_local", "2"]])
        XCTAssertTrue(tracker.update(trusted: [low], presence: [low: presence(low, "Android_AYYHWO9Q.local.", "fe80::1")]).isEmpty)
        XCTAssertEqual(tracker.update(trusted: [low], presence: [low: presence(low, "fe80::1")]).map(\.event), ["peer_endpoints_changed"])
        XCTAssertEqual(tracker.update(trusted: [low], presence: [:]), [PresenceChange(peer: low, event: "peer_lost", endpointKinds: "none", endpointCount: 0)])
        let text = "\(first)"
        XCTAssertFalse(text.contains("AYYHWO9Q") || text.contains("fe80") || text.contains(stranger))
    }

    /// The production failure: the same service comes back with a new mDNS hostname (same kind, same count).
    func testANewHostnameUnderTheSameServiceIsReportedAsAChangeWithoutTheName() {
        let tracker = PresenceTracker()
        _ = tracker.update(trusted: [low], presence: [low: presence(low, "Android_OLD11111.local.")])
        let changes = tracker.update(trusted: [low], presence: [low: presence(low, "Android_NEW22222.local.")])
        XCTAssertEqual(changes.map(\.event), ["peer_endpoints_changed"])
        XCTAssertEqual(changes.first?.endpointKinds, "hostname")
        XCTAssertNotEqual(changes.first?.endpointsHash, endpointsHash(["Android_OLD11111.local."]))
        XCTAssertEqual(changes.first?.endpointsHash.count, 8)
        XCTAssertFalse("\(changes)".contains("NEW22222"))
    }

    func testOnlyOurOwnDialThatNeverConnectedAndWillBeRetriedRefreshesTheEndpoint() {
        XCTAssertTrue(shouldRefreshEndpoint(scheduleReconnect: true, initiatedLocally: true, transportReady: false))
        XCTAssertFalse(shouldRefreshEndpoint(scheduleReconnect: true, initiatedLocally: true, transportReady: true)) // TCP worked: the endpoint is fine
        XCTAssertFalse(shouldRefreshEndpoint(scheduleReconnect: true, initiatedLocally: false, transportReady: false)) // inbound
        XCTAssertFalse(shouldRefreshEndpoint(scheduleReconnect: false, initiatedLocally: true, transportReady: false)) // cancelled / forgotten
    }
}
