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

    func testOnlyTheHeldPhoneThatIsStillShownIsAcceptedOverBle() {
        XCTAssertTrue(MediaContinuityHold.acceptsOverBle(sender: phone, held: phone, shownFrom: phone, bleLinkReady: true, locallyAllowed: true))
        XCTAssertFalse(MediaContinuityHold.acceptsOverBle(sender: phone, held: phone, shownFrom: otherPhone, bleLinkReady: true, locallyAllowed: true),
                       "another phone took the player over TCP: the held phone cannot take it back over BLE")
        XCTAssertFalse(MediaContinuityHold.acceptsOverBle(sender: phone, held: nil, shownFrom: phone, bleLinkReady: true, locallyAllowed: true),
                       "never held (e.g. its session never ended while linked): nothing over BLE")
        XCTAssertFalse(MediaContinuityHold.acceptsOverBle(sender: phone, held: phone, shownFrom: phone, bleLinkReady: false, locallyAllowed: true))
        XCTAssertFalse(MediaContinuityHold.acceptsOverBle(sender: phone, held: phone, shownFrom: phone, bleLinkReady: true, locallyAllowed: false))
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
