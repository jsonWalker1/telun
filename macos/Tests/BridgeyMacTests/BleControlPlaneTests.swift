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

    private func scratchDefaults() -> UserDefaults {
        let suite = "BleControlPlaneTests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        return UserDefaults(suiteName: suite)!
    }

    private func storedRecords(_ defaults: UserDefaults) -> [String] {
        defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(LinkCapabilities.keyPrefix) }
    }

    func testCapabilitiesOfTheFirstSessionSurviveARestart() {
        let defaults = scratchDefaults()
        var caps = LinkCapabilities(defaults: defaults, trustedDeviceIDs: [phone])
        caps.record(phone, ["notifications": true, "battery": true, "files": false])
        let restarted = LinkCapabilities(defaults: defaults, trustedDeviceIDs: [phone]) // BLE-only, no session yet
        XCTAssertTrue(restarted.has(phone, "notifications"))
        XCTAssertTrue(restarted.has(phone, "battery"))
        XCTAssertFalse(restarted.has(phone, "files"))
        XCTAssertTrue(linkOffered(sessionUp: false, linkReady: true, peerTookFeature: restarted.has(phone, "notifications"), locallyAllowed: true))
    }

    func testALaterSessionUpdatesThePersistedCapabilities() {
        let defaults = scratchDefaults()
        var caps = LinkCapabilities(defaults: defaults, trustedDeviceIDs: [phone])
        caps.record(phone, ["notifications": true])
        caps.record(phone, ["notifications": false]) // turned off on the phone, seen over TCP
        XCTAssertFalse(LinkCapabilities(defaults: defaults, trustedDeviceIDs: [phone]).has(phone, "notifications"))
    }

    func testForgetRemovesThePersistedCapabilities() {
        let defaults = scratchDefaults()
        var caps = LinkCapabilities(defaults: defaults, trustedDeviceIDs: [phone])
        caps.record(phone, ["clipboard": true])
        caps.forget(phone)
        XCTAssertTrue(storedRecords(defaults).isEmpty)
        XCTAssertNil(LinkCapabilities(defaults: defaults, trustedDeviceIDs: [phone]).of(phone))
    }

    func testCapabilitiesOfADeviceThatIsNoLongerTrustedAreDroppedAtLoad() {
        let defaults = scratchDefaults()
        var caps = LinkCapabilities(defaults: defaults, trustedDeviceIDs: [phone])
        caps.record(phone, ["clipboard": true])
        let other = "aaaaaaaa-0000-4000-8000-000000000003"
        let loaded = LinkCapabilities(defaults: defaults, trustedDeviceIDs: [other]) // trust gone outside Forget
        XCTAssertFalse(loaded.has(phone, "clipboard"))
        XCTAssertTrue(storedRecords(defaults).isEmpty, "pruned from storage")
        XCTAssertFalse(loaded.has(other, "clipboard"), "never seen")
    }

    func testAnUnreadableRecordIsUnknownNotOffered() {
        let defaults = scratchDefaults()
        defaults.set("not json", forKey: LinkCapabilities.keyPrefix + phone + LinkCapabilities.keySuffix)
        XCTAssertNil(LinkCapabilities(defaults: defaults, trustedDeviceIDs: [phone]).of(phone))
        XCTAssertTrue(storedRecords(defaults).isEmpty)
        XCTAssertNil(decodeLinkCapabilities(#"{"v":2,"features":{"clipboard":true}}"#))
        XCTAssertNil(decodeLinkCapabilities(#"{"v":1,"features":{"clipboard":1}}"#))
        XCTAssertEqual(decodeLinkCapabilities(encodeLinkCapabilities(["clipboard": true])), ["clipboard": true])
    }

    func testTheBluetoothNotePromisesFeaturesOnlyOnceTheyAreKnown() {
        XCTAssertTrue(bluetoothOnlyNote(capabilitiesKnown: true).contains("work"))
        XCTAssertFalse(bluetoothOnlyNote(capabilitiesKnown: false).contains(" work"))
        XCTAssertTrue(bluetoothOnlyNote(capabilitiesKnown: false).contains("once"))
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

    // MARK: PROD-36: features.link

    private func featuresJSON(_ features: [String: Any], version: Int = 1) -> Data {
        try! JSONSerialization.data(withJSONObject: ["version": version, "features": features])
    }

    func testAFullLinkFeatureStateIsTakenAsIs() {
        var all: [String: Any] = [:]
        BridgeyFeature.allCases.forEach { all[$0.rawValue] = true }
        all[BridgeyFeature.files.rawValue] = false
        let capabilities = linkFeatureCapabilities(featuresJSON(all))
        XCTAssertEqual(capabilities?[BridgeyFeature.files.rawValue], false)
        XCTAssertEqual(capabilities?[BridgeyFeature.notifications.rawValue], true)
        XCTAssertEqual(capabilities?.count, BridgeyFeature.allCases.count)
    }

    func testAFeatureALegacyPeerMayOmitCountsAsOffAnyOtherMissingOneIsInvalid() {
        var all: [String: Any] = [:]
        BridgeyFeature.allCases.forEach { all[$0.rawValue] = true }
        all[BridgeyFeature.calls.rawValue] = nil // a legacy peer may omit it
        XCTAssertEqual(linkFeatureCapabilities(featuresJSON(all))?[BridgeyFeature.calls.rawValue], false)
        all[BridgeyFeature.notifications.rawValue] = nil // never omitted by any peer
        XCTAssertNil(linkFeatureCapabilities(featuresJSON(all)))
    }

    func testAWrongVersionOrANonBooleanIsInvalid() {
        var all: [String: Any] = [:]
        BridgeyFeature.allCases.forEach { all[$0.rawValue] = true }
        XCTAssertNil(linkFeatureCapabilities(featuresJSON(all, version: 2)))
        all[BridgeyFeature.files.rawValue] = 1
        XCTAssertNil(linkFeatureCapabilities(featuresJSON(all)))
        XCTAssertNil(linkFeatureCapabilities(Data("not json".utf8)))
    }
}
