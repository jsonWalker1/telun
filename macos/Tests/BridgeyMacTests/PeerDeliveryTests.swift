import XCTest
@testable import BridgeyMac

/// P4: the delivery class declares what a message needs; in P4 every message goes over the addressed
/// peer's TCP session or is not sent - never over BLE, never twice, never to another peer.
final class PeerDeliveryTests: XCTestCase {
    private final class FakeSession {}
    private let local = "00000000-0000-4000-8000-000000000000"
    private let phoneA = "25b15cab-0000-4000-8000-000000000001"
    private let phoneB = "ff185f1a-0000-4000-8000-000000000002"

    private func manager(connected ids: [String]) -> (PeerSessionManager<FakeSession>, [String: FakeSession]) {
        let peers = PeerSessionManager<FakeSession>(localDeviceID: local)
        var sessions: [String: FakeSession] = [:]
        for id in ids {
            let session = FakeSession()
            peers.addPending(session, initiatedLocally: true, expectedDeviceID: id)
            XCTAssertEqual(peers.identify(session, as: id).result, .identified)
            peers.markConnected(session)
            sessions[id] = session
        }
        return (peers, sessions)
    }

    private func deliver(_ peers: PeerSessionManager<FakeSession>, to id: String, kind: String = "media.remote.action",
                         _ deliveryClass: DeliveryClass, linkReady: Bool, enabled: Set<String> = PeerDelivery.enabledSessionIndependentKinds)
        -> (sent: Bool, sessions: [FakeSession]) {
        var used: [FakeSession] = []
        let sent = PeerDelivery.deliver(to: id, kind: kind, deliveryClass: deliveryClass, peers: peers,
                                        sessionIndependentLinkReady: linkReady, enabledKinds: enabled) { used.append($0); return true }
        return (sent, used)
    }

    func testSessionOnlyGoesOverTheAddressedPeersSessionExactlyOnce() {
        let (peers, sessions) = manager(connected: [phoneA])
        let result = deliver(peers, to: phoneA, kind: "clipboard.update", .sessionOnly, linkReady: false)
        XCTAssertTrue(result.sent)
        XCTAssertEqual(result.sessions.count, 1)
        XCTAssertTrue(result.sessions.first === sessions[phoneA])
    }

    func testSessionOnlyNeverSelectsTheSessionIndependentRoute() {
        for connected in [true, false] {
            for linkReady in [true, false] {
                for enabled in [Set<String>(), ["media.remote.action"]] {
                    XCTAssertNotEqual(PeerDelivery.route(kind: "media.remote.action", deliveryClass: .sessionOnly, sessionConnected: connected,
                                                         sessionIndependentLinkReady: linkReady, enabledKinds: enabled), .sessionIndependent)
                }
            }
        }
    }

    func testSmallControlAloneNeverLeavesTheSession() {
        // P5 enables the media kinds only: smallControl on any other kind still never leaves the session.
        let (peers, _) = manager(connected: [])
        let result = deliver(peers, to: phoneA, kind: "telemetry.update", .smallControl, linkReady: true)
        XCTAssertFalse(result.sent, "no session and no enabled kind: not sent, not over BLE")
        XCTAssertTrue(result.sessions.isEmpty)
        XCTAssertEqual(PeerDelivery.route(kind: "telemetry.update", deliveryClass: .smallControl, sessionConnected: false,
                                          sessionIndependentLinkReady: true), .unavailable)
        // Only an explicitly enabled kind, without a session, with a ready link would qualify (a later phase).
        XCTAssertEqual(PeerDelivery.route(kind: "media.remote.action", deliveryClass: .smallControl, sessionConnected: false,
                                          sessionIndependentLinkReady: true, enabledKinds: ["media.remote.action"]), .sessionIndependent)
        XCTAssertEqual(PeerDelivery.route(kind: "media.remote.state", deliveryClass: .smallControl, sessionConnected: false,
                                          sessionIndependentLinkReady: true, enabledKinds: ["media.remote.action"]), .unavailable)
        XCTAssertEqual(PeerDelivery.route(kind: "media.remote.action", deliveryClass: .smallControl, sessionConnected: false,
                                          sessionIndependentLinkReady: false, enabledKinds: ["media.remote.action"]), .unavailable)
    }

    func testDeliveryReachesTheAddressedPeerOnly() {
        let (peers, sessions) = manager(connected: [phoneA, phoneB])
        let result = deliver(peers, to: phoneB, .smallControl, linkReady: false)
        XCTAssertTrue(result.sent)
        XCTAssertTrue(result.sessions.first === sessions[phoneB])
        XCTAssertFalse(result.sessions.contains { $0 === sessions[phoneA] })
    }

    func testAnUnavailablePreferredPeerIsNotReplacedByAnother() {
        let (peers, _) = manager(connected: [phoneA]) // only A is connected; B is the one asked for
        for deliveryClass in [DeliveryClass.sessionOnly, .smallControl] {
            let result = deliver(peers, to: phoneB, deliveryClass, linkReady: true)
            XCTAssertFalse(result.sent)
            XCTAssertTrue(result.sessions.isEmpty, "never another device instead")
        }
    }

    func testTheWireFormatOfTheUnifiedMediaCommandIsUnchanged() throws {
        let message = PairingMessage(kind: "media.remote.action", sessionId: "s", messageId: "m", nonce: "n", ciphertext: "c")
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(message)) as? [String: Any]).keys.sorted()
        XCTAssertEqual(keys, ["ciphertext", "kind", "messageId", "nonce", "sessionId"])
    }

    func testAConnectedSessionAlwaysWinsSoThereIsNoDualSend() {
        let (peers, sessions) = manager(connected: [phoneA])
        let result = deliver(peers, to: phoneA, .smallControl, linkReady: true, enabled: ["media.remote.action"])
        XCTAssertEqual(result.sessions.count, 1, "exactly one delivery")
        XCTAssertTrue(result.sessions.first === sessions[phoneA])
        XCTAssertEqual(PeerDelivery.route(kind: "media.remote.action", deliveryClass: .smallControl, sessionConnected: true,
                                          sessionIndependentLinkReady: true, enabledKinds: ["media.remote.action"]), .session)
    }

    func testBleOnOrOffDoesNotChangeNonMediaMessages() {
        let kinds = ["clipboard.update", "telemetry.update", "notifications.dismiss", "files.offer"]
        for kind in kinds {
            for deliveryClass in [DeliveryClass.sessionOnly, .smallControl] {
                for connected in [true, false] {
                    let off = PeerDelivery.route(kind: kind, deliveryClass: deliveryClass, sessionConnected: connected, sessionIndependentLinkReady: false)
                    let on = PeerDelivery.route(kind: kind, deliveryClass: deliveryClass, sessionConnected: connected, sessionIndependentLinkReady: true)
                    XCTAssertEqual(off, on, "\(kind) \(deliveryClass) connected=\(connected)")
                }
            }
        }
    }

    func testBleKindDirectionsAreDisjoint() {
        XCTAssertTrue(PeerDelivery.bleKindsMacToPhone.isDisjoint(with: PeerDelivery.bleKindsPhoneToMac))
    }

    func testEnabledKindsAreExactlyBothBleDirections() {
        XCTAssertEqual(PeerDelivery.enabledSessionIndependentKinds, PeerDelivery.bleKindsMacToPhone.union(PeerDelivery.bleKindsPhoneToMac))
        XCTAssertEqual(PeerDelivery.bleKindsMacToPhone, ["media.remote.action"])
        XCTAssertEqual(PeerDelivery.bleKindsPhoneToMac, ["media.remote.state", "media.remote.action.ack"])
    }

    func testMacAcceptsExactlyThePhoneToMacDirection() {
        XCTAssertEqual(BleWire.macAcceptedMessageKinds, PeerDelivery.bleKindsPhoneToMac)
    }

    func testTheMacSendsOnlyPhoneBoundKindsOverBle() {
        XCTAssertEqual(PeerDelivery.bleSendKinds, PeerDelivery.bleKindsMacToPhone)
        for kind in PeerDelivery.bleKindsPhoneToMac {
            XCTAssertEqual(PeerDelivery.route(kind: kind, deliveryClass: .smallControl, sessionConnected: false,
                                              sessionIndependentLinkReady: true, enabledKinds: PeerDelivery.bleSendKinds), .unavailable, kind)
        }
        XCTAssertEqual(PeerDelivery.route(kind: "media.remote.action", deliveryClass: .smallControl, sessionConnected: false,
                                          sessionIndependentLinkReady: true, enabledKinds: PeerDelivery.bleSendKinds), .sessionIndependent)
    }

    func testASuspectSessionIsSkippedOnlyByKindsThatHaveTheLink() {
        let ble = PeerDelivery.bleSendKinds
        let action = "media.remote.action"
        XCTAssertTrue(PeerDelivery.sessionUsable(kind: action, deliveryClass: .smallControl, enabledKinds: ble, sessionSuspect: false))
        XCTAssertFalse(PeerDelivery.sessionUsable(kind: action, deliveryClass: .smallControl, enabledKinds: ble, sessionSuspect: true))
        // A smallControl kind the link may not carry has no other route: the suspect session is still tried.
        XCTAssertTrue(PeerDelivery.sessionUsable(kind: "telemetry.update", deliveryClass: .smallControl, enabledKinds: ble, sessionSuspect: true))
        // Clipboard, files, KVM...: no other route, so a suspect session is still tried (unchanged).
        XCTAssertTrue(PeerDelivery.sessionUsable(kind: "clipboard.update", deliveryClass: .sessionOnly, enabledKinds: ble, sessionSuspect: true))
        XCTAssertTrue(PeerDelivery.sessionUsable(kind: action, deliveryClass: .sessionOnly, enabledKinds: ble, sessionSuspect: true))
    }
}
