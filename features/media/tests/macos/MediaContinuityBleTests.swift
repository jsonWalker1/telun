import XCTest
@testable import BridgeyMac

/// P5: Media Continuity over BLE on the Mac - transport choice, the held player, ordering, limits.
final class MediaContinuityBleTests: XCTestCase {
    private final class FakeSession {}
    private let local = "00000000-0000-4000-8000-000000000000"
    private let phone = "25b15cab-0000-4000-8000-000000000001"
    private let otherPhone = "ff185f1a-0000-4000-8000-000000000002"

    private func manager(connected ids: [String]) -> PeerSessionManager<FakeSession> {
        let peers = PeerSessionManager<FakeSession>(localDeviceID: local)
        for id in ids {
            let session = FakeSession()
            peers.addPending(session, initiatedLocally: true, expectedDeviceID: id)
            _ = peers.identify(session, as: id)
            peers.markConnected(session)
        }
        return peers
    }

    /// The Mac's real send decision for a media command: TCP session, else the BLE link of that phone.
    private func sendCommand(_ peers: PeerSessionManager<FakeSession>, to id: String, linked: Set<String>) -> (sent: Bool, tcp: Int, ble: Int) {
        var tcp = 0, ble = 0
        let sent = PeerDelivery.deliver(to: id, kind: "media.remote.action", deliveryClass: .smallControl, peers: peers,
                                        sessionIndependentLinkReady: linked.contains(id),
                                        viaSessionIndependent: { ble += 1; return true }) { _ in tcp += 1; return true }
        return (sent, tcp, ble)
    }

    func testTcpAvailableTheCommandGoesOverTcpOnly() {
        let r = sendCommand(manager(connected: [phone]), to: phone, linked: [phone])
        XCTAssertEqual([r.tcp, r.ble], [1, 0])
    }

    func testNoTcpAndAnAuthenticatedLinkToTheSamePhoneTheCommandGoesOverBle() {
        let r = sendCommand(manager(connected: []), to: phone, linked: [phone])
        XCTAssertTrue(r.sent)
        XCTAssertEqual([r.tcp, r.ble], [0, 1])
    }

    func testNeitherTransportNothingIsSent() {
        let r = sendCommand(manager(connected: []), to: phone, linked: [])
        XCTAssertFalse(r.sent)
        XCTAssertEqual([r.tcp, r.ble], [0, 0])
    }

    func testALinkToAnotherPhoneIsNeverUsed() {
        let r = sendCommand(manager(connected: [otherPhone]), to: phone, linked: [otherPhone])
        XCTAssertFalse(r.sent, "neither the other phone's session nor its link stands in")
        XCTAssertEqual([r.tcp, r.ble], [0, 0])
    }

    func testOnlyMediaKindsMayUseBleAndOnlyAsSmallControl() {
        XCTAssertEqual(PeerDelivery.enabledSessionIndependentKinds, ["media.remote.action", "media.remote.action.ack", "media.remote.state"])
        for kind in ["clipboard.update", "notifications.dismiss", "telemetry.update", "files.offer"] {
            XCTAssertEqual(PeerDelivery.route(kind: kind, deliveryClass: .smallControl, sessionConnected: false, sessionIndependentLinkReady: true), .unavailable, kind)
        }
        XCTAssertEqual(PeerDelivery.route(kind: "media.remote.action", deliveryClass: .sessionOnly, sessionConnected: false, sessionIndependentLinkReady: true), .unavailable)
    }

    func testBleFlagOffKeepsTodaysBehaviour() {
        // Flag off: BleCentral does not exist, so no link is ever ready.
        XCTAssertEqual(sendCommand(manager(connected: [phone]), to: phone, linked: []).tcp, 1)
        XCTAssertFalse(sendCommand(manager(connected: []), to: phone, linked: []).sent)
    }

    // MARK: - The held player (MediaContinuityHold)

    func testTcpLostButBleKeptThePlayerStays() {
        XCTAssertTrue(MediaContinuityHold.keepOnSessionEnd(phone: phone, shownFrom: phone, mediaFlowedOverTCP: true, bleLinkReady: true, locallyAllowed: true))
        XCTAssertFalse(MediaContinuityHold.keepOnSessionEnd(phone: phone, shownFrom: phone, mediaFlowedOverTCP: true, bleLinkReady: false, locallyAllowed: true), "no link: cleared as before")
        XCTAssertFalse(MediaContinuityHold.keepOnSessionEnd(phone: phone, shownFrom: phone, mediaFlowedOverTCP: false, bleLinkReady: true, locallyAllowed: true), "media never flowed: cleared")
        XCTAssertFalse(MediaContinuityHold.keepOnSessionEnd(phone: phone, shownFrom: phone, mediaFlowedOverTCP: true, bleLinkReady: true, locallyAllowed: false), "media turned off here")
        XCTAssertFalse(MediaContinuityHold.keepOnSessionEnd(phone: phone, shownFrom: otherPhone, mediaFlowedOverTCP: true, bleLinkReady: true, locallyAllowed: true), "not the shown phone")
    }

    func testTcpAndBleLostThePlayerIsReleased() {
        XCTAssertTrue(MediaContinuityHold.releaseOnLinkLost(phone: phone, held: phone, tcpConnected: false, linkStillReady: false))
        XCTAssertFalse(MediaContinuityHold.releaseOnLinkLost(phone: phone, held: phone, tcpConnected: true, linkStillReady: false), "TCP is back: keep")
        XCTAssertFalse(MediaContinuityHold.releaseOnLinkLost(phone: phone, held: phone, tcpConnected: false, linkStillReady: true),
                       "a replacement link is already ready")
        XCTAssertFalse(MediaContinuityHold.releaseOnLinkLost(phone: phone, held: otherPhone, tcpConnected: false, linkStillReady: false), "not the held phone")
    }

    private func accepts(sender: String? = nil, held: String?, shown: String?, flowed: Bool = false,
                         link: Bool = true, allowed: Bool = true) -> Bool {
        MediaContinuityHold.acceptsOverBle(sender: sender ?? phone, held: held, shownFrom: shown, mediaFlowedOverTCP: flowed,
                                           bleLinkReady: link, locallyAllowed: allowed)
    }

    func testOnlyTheHeldPhoneThatIsStillShownIsAcceptedOverBle() {
        XCTAssertTrue(accepts(held: phone, shown: phone))
        XCTAssertFalse(accepts(held: phone, shown: otherPhone, flowed: true),
                       "another phone took the player over TCP: the held phone cannot take it back over BLE")
        XCTAssertFalse(accepts(held: phone, shown: phone, link: false))
        XCTAssertFalse(accepts(held: phone, shown: phone, allowed: false))
    }

    func testTheShownPhoneWhoseMediaFlowedOverTcpSwitchesToBleWithoutWaitingForTheHeartbeat() {
        // Test 4: the phone uses its link only once its own TCP session is gone; the Mac's session may
        // still exist (~30 s heartbeat) - the shown player is accepted at once.
        XCTAssertTrue(accepts(held: nil, shown: phone, flowed: true))
    }

    func testABleLinkAloneNeverCreatesOrRevivesAPlayer() {
        // Test 7: linked and authenticated, but nothing of its media is shown or flowed over TCP.
        XCTAssertFalse(accepts(held: nil, shown: nil, flowed: false), "no player at all: a link does not create one")
        XCTAssertFalse(accepts(held: nil, shown: phone, flowed: false), "never flowed over TCP")
        XCTAssertFalse(accepts(held: nil, shown: nil, flowed: true), "released player: not revived over BLE")
        XCTAssertFalse(accepts(sender: otherPhone, held: phone, shown: phone, flowed: true), "a non-target phone")
        XCTAssertFalse(accepts(sender: otherPhone, held: nil, shown: phone, flowed: true))
        XCTAssertFalse(accepts(held: nil, shown: phone, flowed: true, allowed: false), "Media turned off here")
        XCTAssertFalse(accepts(held: nil, shown: phone, flowed: true, link: false))
    }

    func testASessionKnownNotToReachThePhoneIsNotUsedForCommands() {
        // Test 4: the session still exists here, but the phone already reaches this Mac over BLE.
        let peers = manager(connected: [phone])
        var tcp = 0, ble = 0
        let sent = PeerDelivery.deliver(to: phone, kind: "media.remote.action", deliveryClass: .smallControl, peers: peers,
                                        sessionIndependentLinkReady: true, sessionUsable: false,
                                        viaSessionIndependent: { ble += 1; return true }) { _ in tcp += 1; return true }
        XCTAssertTrue(sent)
        XCTAssertEqual([tcp, ble], [0, 1], "exactly one copy, over the link")
        // Without a link it is not sent at all (never the dead session, never another phone).
        tcp = 0; ble = 0
        XCTAssertFalse(PeerDelivery.deliver(to: phone, kind: "media.remote.action", deliveryClass: .smallControl, peers: peers,
                                            sessionIndependentLinkReady: false, sessionUsable: false,
                                            viaSessionIndependent: { ble += 1; return true }) { _ in tcp += 1; return true })
        XCTAssertEqual([tcp, ble], [0, 0])
        // A session-only message still uses the session: only media commands follow the suspicion.
        tcp = 0
        XCTAssertTrue(PeerDelivery.deliver(to: phone, kind: "clipboard.update", deliveryClass: .sessionOnly, peers: peers,
                                           sessionIndependentLinkReady: true) { _ in tcp += 1; return true })
        XCTAssertEqual(tcp, 1)
    }

    // MARK: - The path media commands take (MediaContinuityHold.path)

    func testTheSessionIsThePathWhileItReachesThePhone() {
        // Test 1: a healthy session wins, whatever the link does.
        XCTAssertEqual(MediaContinuityHold.path(tcpConnected: true, tcpSuspect: false, bleAccepted: true), .tcp)
        XCTAssertEqual(MediaContinuityHold.path(tcpConnected: true, tcpSuspect: false, bleAccepted: false), .tcp,
                       "test 2: Bluetooth off - the session stays the path")
    }

    func testTheLinkIsThePathOnlyOnceTheSessionIsKnownNotToReachThePhone() {
        // Test 3: the phone already uses its link - no wait for the heartbeat.
        XCTAssertEqual(MediaContinuityHold.path(tcpConnected: true, tcpSuspect: true, bleAccepted: true), .ble)
        XCTAssertEqual(MediaContinuityHold.path(tcpConnected: false, tcpSuspect: false, bleAccepted: true), .ble)
        XCTAssertEqual(MediaContinuityHold.path(tcpConnected: true, tcpSuspect: true, bleAccepted: false), .none,
                       "the dead session is not a path, and an unaccepted link is not one either")
        XCTAssertEqual(MediaContinuityHold.path(tcpConnected: false, tcpSuspect: false, bleAccepted: false), .none)
    }

    func testABriefLinkDropIsAGraceNotTheEndOfTheSession() {
        // Test 5/10: both gone - unreachable for the grace (not released at once); TCP or a replacement
        // link back - nothing to wait for.
        XCTAssertGreaterThan(MediaContinuityHold.unreachableGrace, BleCentral.silenceLimit + 10,
                             "longer than one link drop + relink (~25 s observed)")
        XCTAssertTrue(MediaContinuityHold.releaseOnLinkLost(phone: phone, held: phone, tcpConnected: false, linkStillReady: false))
        // While unreachable it is still the held phone: its next link is accepted again (held == sender).
        XCTAssertTrue(accepts(held: phone, shown: phone, flowed: false))
    }

    // MARK: - State over BLE

    @MainActor
    func testANewerStateFollowedByAnOlderOneKeepsTheNewer() {
        let controller = MediaRemoteController()
        controller.allowed = { true }
        XCTAssertTrue(controller.receive(MediaRemoteStatePayload(version: 1, generation: 3, sequence: 9, hasSession: true, title: "New"), from: phone))
        XCTAssertFalse(controller.receive(MediaRemoteStatePayload(version: 1, generation: 3, sequence: 8, hasSession: true, title: "Old"), from: phone),
                       "received is not applied")
        XCTAssertEqual(controller.state.title, "New")
        // The TCP resync after reconnect continues the same counters: a duplicate is not applied twice.
        XCTAssertFalse(controller.receive(MediaRemoteStatePayload(version: 1, generation: 3, sequence: 9, hasSession: true, title: "New"), from: phone))
        XCTAssertTrue(controller.receive(MediaRemoteStatePayload(version: 1, generation: 3, sequence: 10, hasSession: true, title: "Next"), from: phone))
    }

    func testOversizedOrUnacceptedMessagesAreRefusedOnTheLink() {
        let accepted: Set<String> = ["media.remote.state", "media.remote.action.ack"]
        let small = Data(#"{"version":1}"#.utf8)
        let message = BleWire.appMessage(kind: "media.remote.state", plaintext: small)!
        XCTAssertEqual(BleWire.parseAppMessage(message, accepted: accepted)?.plaintext, small)
        XCTAssertNil(BleWire.parseAppMessage(BleWire.appMessage(kind: "clipboard.update", plaintext: small)!, accepted: accepted), "not a media kind")
        XCTAssertNil(BleWire.appMessage(kind: "media.remote.state", plaintext: Data(count: BleWire.maxMessagePlaintext + 1)), "too large to send")
        let forged: [String: Any] = ["t": "msg", "kind": "media.remote.state", "p": String(repeating: "a", count: BleWire.maxMessagePlaintext + 1)]
        XCTAssertNil(BleWire.parseAppMessage(forged, accepted: accepted), "too large to accept")
    }
}
