import XCTest
@testable import TelunMac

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
        let result = deliver(peers, to: phoneA, kind: "ping.request", .smallControl, linkReady: true)
        XCTAssertFalse(result.sent, "no session and no enabled kind: not sent, not over BLE")
        XCTAssertTrue(result.sessions.isEmpty)
        XCTAssertEqual(PeerDelivery.route(kind: "ping.request", deliveryClass: .smallControl, sessionConnected: false,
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
        let message = PairingMessage(kind: "media.remote.action", sessionId: "s", messageId: "m", payload: "cA==")
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(message)) as? [String: Any]).keys.sorted()
        XCTAssertEqual(keys, ["kind", "messageId", "payload", "sessionId"], "TLS step 5: the payload as is, no V1 nonce or ciphertext")
    }

    func testAConnectedSessionAlwaysWinsSoThereIsNoDualSend() {
        let (peers, sessions) = manager(connected: [phoneA])
        let result = deliver(peers, to: phoneA, .smallControl, linkReady: true, enabled: ["media.remote.action"])
        XCTAssertEqual(result.sessions.count, 1, "exactly one delivery")
        XCTAssertTrue(result.sessions.first === sessions[phoneA])
        XCTAssertEqual(PeerDelivery.route(kind: "media.remote.action", deliveryClass: .smallControl, sessionConnected: true,
                                          sessionIndependentLinkReady: true, enabledKinds: ["media.remote.action"]), .session)
    }

    func testBleOnOrOffDoesNotChangeMessagesOffTheBleTables() {
        let kinds = ["ping.request", "notifications.sync", "files.offer"]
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

    func testOnlyTheSymmetricControlKindsTravelBothWays() {
        XCTAssertEqual(PeerDelivery.bleKindsMacToPhone.intersection(PeerDelivery.bleKindsPhoneToMac),
                       ["clipboard.update", "clipboard.rich", "clipboard.ack", "clipboard.rejected", "battery.update",
                       "telemetry.update", "telemetry.subscribe", "telemetry.unsubscribe",
                       "find.start", "find.stop", "find.started", "find.stopped", "features.link", "link.mode"])
    }

    func testEnabledKindsAreExactlyBothBleDirections() {
        XCTAssertEqual(PeerDelivery.enabledSessionIndependentKinds, PeerDelivery.bleKindsMacToPhone.union(PeerDelivery.bleKindsPhoneToMac))
        XCTAssertEqual(PeerDelivery.bleKindsMacToPhone,
                       ["media.remote.action", "notifications.action", "notifications.dismiss", "notifications.dismissMany", "clipboard.update", "clipboard.rich", "clipboard.ack",
                        "clipboard.rejected", "battery.update", "telemetry.update", "telemetry.subscribe", "telemetry.unsubscribe",
                        "find.start", "find.stop", "find.started", "find.stopped", "attention.report", "attention.setting", "phone.request", "sms.send", "calls.request", "features.link", "link.mode"])
        XCTAssertEqual(PeerDelivery.bleKindsPhoneToMac,
                       ["media.remote.state", "media.remote.action.ack", "notifications.post", "notifications.remove",
                       "clipboard.update", "clipboard.rich", "clipboard.ack", "clipboard.rejected", "battery.update",
                       "telemetry.update", "telemetry.subscribe", "telemetry.unsubscribe",
                       "find.start", "find.stop", "find.started", "find.stopped", "attention.state", "phone.page", "phone.changed", "sms.sent",
                        "calls.started", "calls.confirmation_required", "calls.rejected", "features.link", "net.hotspot", "link.mode"])
        // BLE CONTROL PLANE: never sync, large data or session control (dismissals: D3, Mac -> phone only).
        for kind in ["notifications.sync", "files.offer", "files.chunk",
                     "video.offer", "input.offer", "calls.action", "calls.state", "features.update", "ping.request"] {
            XCTAssertFalse(PeerDelivery.enabledSessionIndependentKinds.contains(kind), kind)
        }
    }

    func testMacAcceptsExactlyThePhoneToMacDirection() {
        XCTAssertEqual(BleWire.macAcceptedMessageKinds, PeerDelivery.bleKindsPhoneToMac)
    }

    func testTheMacSendsOnlyPhoneBoundKindsOverBle() {
        XCTAssertEqual(PeerDelivery.bleSendKinds, PeerDelivery.bleKindsMacToPhone)
        for kind in PeerDelivery.bleKindsPhoneToMac.subtracting(PeerDelivery.bleKindsMacToPhone) {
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
        XCTAssertTrue(PeerDelivery.sessionUsable(kind: "ping.request", deliveryClass: .smallControl, enabledKinds: ble, sessionSuspect: true))
        // Clipboard, files, KVM...: no other route, so a suspect session is still tried (unchanged).
        XCTAssertTrue(PeerDelivery.sessionUsable(kind: "clipboard.update", deliveryClass: .sessionOnly, enabledKinds: ble, sessionSuspect: true))
        XCTAssertTrue(PeerDelivery.sessionUsable(kind: action, deliveryClass: .sessionOnly, enabledKinds: ble, sessionSuspect: true))
    }

    // MARK: - The transport state (PeerTransportState) is what send(to:) routes on

    private func deliver(_ peers: PeerSessionManager<FakeSession>, to id: String, kind: String, _ deliveryClass: DeliveryClass,
                         _ transport: PeerTransportState) -> [String] {
        var used: [String] = []
        PeerDelivery.deliver(to: id, kind: kind, deliveryClass: deliveryClass, peers: peers, transport: transport,
                             viaSessionIndependent: { used.append("ble"); return true }) { _ in used.append("tcp"); return true }
        return used
    }

    func testTheTransportStateSkipsASuspectSessionOnlyForKindsThisMacSendsOverTheLink() {
        let (peers, _) = manager(connected: [phoneA])
        let suspect = PeerTransportState(sessionSuspect: true, linkReady: true)
        XCTAssertEqual(deliver(peers, to: phoneA, kind: "media.remote.action", .smallControl, suspect), ["ble"])
        XCTAssertEqual(deliver(peers, to: phoneA, kind: "media.remote.action", .smallControl, PeerTransportState(linkReady: true)), ["tcp"],
                       "a healthy session wins over the link")
        // A phone-to-Mac kind is never sent from here over BLE, so a suspect session is still its route.
        XCTAssertEqual(deliver(peers, to: phoneA, kind: "media.remote.state", .smallControl, suspect), ["tcp"])
        XCTAssertEqual(deliver(peers, to: phoneA, kind: "clipboard.update", .sessionOnly, suspect), ["tcp"])
        // Suspect session and no link: the command is not sent at all (never the dead session).
        XCTAssertEqual(deliver(peers, to: phoneA, kind: "media.remote.action", .smallControl, PeerTransportState(sessionSuspect: true)), [])
    }

    func testTheTransportStateNeverUsesTheLinkForAnotherPeerOrWithoutIt() {
        let (peers, _) = manager(connected: [])
        XCTAssertEqual(deliver(peers, to: phoneB, kind: "media.remote.action", .smallControl, PeerTransportState(linkReady: true)), ["ble"])
        XCTAssertEqual(deliver(peers, to: phoneB, kind: "media.remote.action", .smallControl, PeerTransportState()), [])
        XCTAssertEqual(deliver(peers, to: phoneB, kind: "clipboard.update", .sessionOnly, PeerTransportState(linkReady: true)), [])
    }

    func testTheLinkReceiveGateAcceptsExactlyThePhoneToMacTable() {
        for kind in PeerDelivery.bleKindsPhoneToMac { XCTAssertTrue(PeerDelivery.acceptsOverLink(kind: kind), kind) }
        for kind in PeerDelivery.bleKindsMacToPhone.subtracting(PeerDelivery.bleKindsPhoneToMac).union(["files.offer", "input.offer", "pairing.request",
                                                           "media.remote.state ", "MEDIA.REMOTE.STATE", ""]) {
            XCTAssertFalse(PeerDelivery.acceptsOverLink(kind: kind), kind)
        }
        XCTAssertEqual(BleWire.macAcceptedMessageKinds, PeerDelivery.bleKindsPhoneToMac, "BleWire and the gate share one table")
    }
}
