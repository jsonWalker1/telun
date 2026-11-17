import XCTest
@testable import BridgeyMac

/// BLE CONTROL PLANE: link-only eligibility, remembered capabilities, clipboard BLE form and dedup.
final class BleControlPlaneTests: XCTestCase {
    private let phone = "25b15cab-0000-4000-8000-000000000001"

    func testALinkAloneIsUsedOnlyWithoutASessionWithALinkTheFeatureAndTheGrant() {
        XCTAssertTrue(linkOffered(sessionUp: false, linkReady: true, peerTookFeature: true, locallyAllowed: true))
        XCTAssertFalse(linkOffered(sessionUp: true, linkReady: true, peerTookFeature: true, locallyAllowed: true), "a session decides")
        XCTAssertFalse(linkOffered(sessionUp: false, linkReady: false, peerTookFeature: true, locallyAllowed: true), "no link")
        XCTAssertFalse(linkOffered(sessionUp: false, linkReady: true, peerTookFeature: false, locallyAllowed: true), "never took it")
        XCTAssertFalse(linkOffered(sessionUp: false, linkReady: true, peerTookFeature: true, locallyAllowed: false), "grant revoked")
    }

    func testCapabilitiesOfTheLastSessionAreRememberedReplacedAndForgotten() {
        var caps = LinkCapabilities()
        XCTAssertFalse(caps.has(phone, "clipboard"))
        caps.record(phone, ["clipboard": true, "battery": false])
        XCTAssertTrue(caps.has(phone, "clipboard"))
        XCTAssertFalse(caps.has(phone, "battery"))
        caps.record(phone, ["clipboard": false])
        XCTAssertFalse(caps.has(phone, "clipboard"), "the next session turned it off")
        caps.record(phone, ["clipboard": true])
        caps.forget(phone)
        XCTAssertFalse(caps.has(phone, "clipboard"), "Forget")
    }

    func testTheClipboardBleFormCarriesTheMessageIdAndRoundTrips() {
        let ble = bleClipboardPlaintext(messageID: "id-1", plaintext: Data("Ahoj 😀".utf8))!
        let parsed = parseBleClipboard(ble)!
        XCTAssertEqual(parsed.messageID, "id-1")
        XCTAssertEqual(String(data: parsed.body, encoding: .utf8), "Ahoj 😀")
        let ack = parseBleClipboard(bleClipboardPlaintext(messageID: "id-2", plaintext: Data())!)!
        XCTAssertEqual(ack.messageID, "id-2")
        XCTAssertTrue(ack.body.isEmpty)
    }

    func testClipboardThatDoesNotFitOneBleMessageIsNotSentOverBle() {
        XCTAssertNil(bleClipboardPlaintext(messageID: "id", plaintext: Data(repeating: 0x61, count: BleWire.maxMessagePlaintext)))
        XCTAssertLessThanOrEqual(bleClipboardPlaintext(messageID: "id", plaintext: Data(repeating: 0x61, count: 7_000))!.count,
                                 BleWire.maxMessagePlaintext)
        XCTAssertNil(bleClipboardPlaintext(messageID: "", plaintext: Data("x".utf8)))
        XCTAssertNil(parseBleClipboard(Data("not json".utf8)))
        XCTAssertNil(parseBleClipboard(Data(#"{"body":"x"}"#.utf8)))
    }

    func testTheSameBleFormIsReadOnBothPlatforms() {
        // The exact bytes Android's bleClipboardPlaintext("id-1", "x") produces (org.json key order).
        XCTAssertEqual(parseBleClipboard(Data(#"{"messageId":"id-1","body":"x"}"#.utf8))?.messageID, "id-1")
    }

    func testARetriedClipboardIsAppliedOnceAndIdsArePerSenderAndBounded() {
        var ids = RecentLinkMessageIDs(limit: 2)
        XCTAssertTrue(ids.accept(phone, "a"))
        XCTAssertFalse(ids.accept(phone, "a"), "the retry")
        XCTAssertTrue(ids.accept("other", "a"))
        XCTAssertTrue(ids.accept(phone, "b"))
        XCTAssertTrue(ids.accept(phone, "c"))
        XCTAssertTrue(ids.accept(phone, "a"), "evicted beyond the bound")
        ids.forget(phone)
        XCTAssertTrue(ids.accept(phone, "b"))
    }
}
