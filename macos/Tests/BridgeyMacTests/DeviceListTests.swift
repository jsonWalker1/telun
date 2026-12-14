import XCTest
@testable import BridgeyMac

/// MD-4 device list: presentation of the directory, selection as UI state, explicit targets.
final class DeviceListTests: XCTestCase {
    private let phone = "10000000-0000-4000-8000-00000000000a"
    private let mac = "20000000-0000-4000-8000-00000000000b"
    private let air = "30000000-0000-4000-8000-00000000000c"

    private func entry(_ id: String, _ name: String, _ platform: DevicePlatform, _ kind: DeviceKind,
                       connected: Bool = true, routed: Bool = false) -> DeviceDirectoryEntry {
        DeviceDirectoryEntry(deviceID: id, name: name, isTrusted: true, connection: connected ? .connected : .offline,
                             capabilities: connected ? ["ping": true, "find_device": true] : nil,
                             platform: platform, kind: kind, isRouted: routed)
    }

    private var three: [DeviceDirectoryEntry] {
        // As the directory returns them: sorted by name.
        [entry(air, "MacBook Air", .macos, .computer),
         entry(phone, "S23 Ultra", .android, .phone),
         entry(mac, "Tomášův MacBook", .macos, .computer)]
    }

    // MARK: - P5: a phone reachable only over BLE

    func testTcpLostWithAnAuthenticatedBleLinkKeepsThePhoneListed() {
        // Test 1: TCP gone, link authenticated - the card (and the held player in it) stays.
        let items = DeviceList.items([entry(phone, "S23 Ultra", .android, .phone, connected: false)], bluetoothLinked: [phone])
        XCTAssertEqual(items.map(\.deviceID), [phone])
        XCTAssertTrue(items[0].isConnected)
        XCTAssertTrue(items[0].bluetoothOnly)
        XCTAssertEqual(DeviceList.reconcile(selected: phone, items: items), phone, "the selection is kept")
    }

    func testTcpLostWithoutABleLinkTheDeviceGoesAsBefore() {
        // Test 2.
        XCTAssertEqual(DeviceList.items([entry(phone, "S23 Ultra", .android, .phone, connected: false)]), [])
        XCTAssertEqual(DeviceList.items([entry(phone, "S23 Ultra", .android, .phone, connected: false)], bluetoothLinked: [mac]), [],
                       "another device's link does not keep this one")
    }

    func testTcpAndBleTogetherIsOneEntryNotBluetoothOnly() {
        let items = DeviceList.items([entry(phone, "S23 Ultra", .android, .phone)], bluetoothLinked: [phone])
        XCTAssertEqual(items.count, 1, "never a duplicate")
        XCTAssertFalse(items[0].bluetoothOnly)
    }

    private func reach(tcp: PeerConnectionState = .offline, tcpAgo: TimeInterval? = 2, lastDisconnect: Bool = false,
                       ble: BleLinkStatus? = nil, bleRunning: Bool = true, bluetoothOn: Bool? = true,
                       resync: Set<String> = [], bleMedia: Bool = false) -> PeerReachability {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let link = lastDisconnect ? LinkOutageTracker.PeerLink(lastDisconnect: (reason: .heartbeat, atMs: 1)) : nil
        return PeerReachabilityBuilder.build(.init(
            deviceID: phone, tcpState: tcp, tcpLastReceivedAt: tcpAgo.map { now.addingTimeInterval(-$0) }, tcpHeartbeatSupported: true,
            link: link, bleRunning: bleRunning, bluetoothOn: bluetoothOn, bleLink: ble, presence: nil, capabilitiesReceived: true,
            resyncVerified: resync, bleMediaVerified: bleMedia, peerIsAndroid: true, preferred: false, active: false), now: now)
    }

    private func link(silence: TimeInterval) -> BleLinkStatus {
        let now = Date(timeIntervalSince1970: 1_000_000)
        return BleLinkStatus(session: "a73941af", authenticatedAt: now.addingTimeInterval(-60), lastReceivedAt: now.addingTimeInterval(-silence))
    }

    private func status(_ r: PeerReachability, path: MediaPath, suspect: Bool = false, player: Bool = false,
                        unreachable: Bool = false) -> DeviceConnectionStatus {
        DeviceConnectionStatus.make(r, path: path, tcpSuspect: suspect, playerShown: player, heldUnreachable: unreachable)
    }

    func testTcpOnly() {
        let s = status(reach(tcp: .connected, bluetoothOn: true, resync: ["media"]), path: .tcp, player: true)
        XCTAssertEqual(s.tcp.text, "Local network: connected")
        XCTAssertEqual(s.ble?.text, "Bluetooth: no link")
        XCTAssertEqual(s.media?.text, "Player: live")
        XCTAssertEqual(s.reachable, "reachable")
        XCTAssertNil(status(reach(tcp: .connected, bleRunning: false), path: .tcp).ble, "BLE off on this Mac: nothing said about it")
    }

    func testBothTransportsUpTheLinkIsStandbyNotTheMediaPath() {
        let s = status(reach(tcp: .connected, ble: link(silence: 2), resync: ["media"]), path: .tcp, player: true)
        XCTAssertEqual(s.tcp.text, "Local network: connected")
        XCTAssertEqual(s.ble?.text, "Bluetooth: linked", "not 'carrying media' while the session carries it")
        XCTAssertEqual(s.media?.text, "Player: live")
    }

    func testBleOnlyKeepsThePhoneAndSaysTheSessionIsLostNotThatWifiIsOff() {
        let s = status(reach(lastDisconnect: true, ble: link(silence: 2), bleMedia: true), path: .ble, player: true)
        XCTAssertEqual(s.tcp.text, "Local network: session lost")
        XCTAssertFalse(s.tcp.text.contains("Wi-Fi"))
        XCTAssertEqual(s.ble?.text, "Bluetooth: linked · carrying media")
        XCTAssertEqual(s.media?.text, "Player: live over Bluetooth")
        XCTAssertEqual(s.reachable, "reachable")
    }

    func testAStaleLinkIsNotResponsiveAndItsMediaIsOnlyLastKnown() {
        let s = status(reach(ble: link(silence: 17), bleMedia: true), path: .ble, player: true)
        XCTAssertEqual(s.ble?.text, "Bluetooth: linked, no reply for 17 s")
        XCTAssertEqual(s.ble?.tone, .warning)
        XCTAssertEqual(s.media?.text, "Player: last known state", "never presented as fresh")
    }

    func testAStaleOrSuspectSessionIsNotResponding() {
        XCTAssertEqual(status(reach(tcp: .connected, tcpAgo: 40), path: .tcp).tcp.text, "Local network: not responding")
        XCTAssertEqual(status(reach(tcp: .connected, tcpAgo: 40, resync: ["media"]), path: .tcp, player: true).media?.text,
                       "Player: last known state")
        XCTAssertEqual(status(reach(tcp: .connected, ble: link(silence: 1)), path: .ble, suspect: true).tcp.text,
                       "Local network: not responding (phone uses Bluetooth)")
    }

    func testBothUnavailableIsUnknownNotOffline() {
        let s = status(reach(lastDisconnect: true, bluetoothOn: true), path: .none, player: true, unreachable: true)
        XCTAssertEqual(s.reachable, "unknown")
        XCTAssertEqual(s.media?.text, "Player: last known state · phone unreachable")
        XCTAssertEqual(status(reach(bluetoothOn: nil), path: .none).ble?.text, "Bluetooth: unknown", "the radio state was not readable")
        XCTAssertEqual(status(reach(bluetoothOn: false), path: .none).ble?.text, "Bluetooth: off or not allowed on this Mac")
        XCTAssertEqual(status(reach(), path: .none).tcp.text, "Local network: not connected", "no session yet: nothing lost")
        XCTAssertEqual(status(reach(tcp: .connecting), path: .none).tcp.text, "Local network: connecting…")
    }

    func testNoPlayerNoPlayerLine() {
        XCTAssertNil(status(reach(tcp: .connected), path: .tcp).media)
    }

    func testForgottenPhoneIsNotKeptByAnything() {
        // forget() removes it from the directory and from the kept set; nothing else lists it.
        XCTAssertEqual(DeviceList.items([], bluetoothLinked: [phone]), [], "a kept id without a directory entry is never listed")
    }

    func testEmptyDirectory() {
        XCTAssertEqual(DeviceList.items([]), [])
        XCTAssertNil(DeviceList.reconcile(selected: phone, items: []))
        XCTAssertEqual(DeviceList.target(selected: nil, eligible: []), DeviceTarget.none)
    }

    func testOneDevice() {
        let items = DeviceList.items([entry(phone, "S23 Ultra", .android, .phone)])
        XCTAssertEqual(items.map(\.name), ["S23 Ultra"])
        XCTAssertEqual(items[0].detail, "Android · Phone")
        XCTAssertEqual(DeviceList.reconcile(selected: nil, items: items), phone, "a single device needs no choice")
    }

    func testTwoAndThreeDevicesAreAllVisible() {
        XCTAssertEqual(DeviceList.items(Array(three.prefix(2))).count, 2)
        let items = DeviceList.items(three)
        XCTAssertEqual(items.map(\.name), ["MacBook Air", "S23 Ultra", "Tomášův MacBook"])
        XCTAssertEqual(items.map(\.detail), ["macOS · Computer", "Android · Phone", "macOS · Computer"])
        XCTAssertNil(DeviceList.reconcile(selected: nil, items: items), "several devices: nothing is chosen for the user")
    }

    func testOrderingIsDeterministicConnectedFirst() {
        var entries = three
        entries[0] = entry(air, "MacBook Air", .macos, .computer, connected: false)
        let all = DeviceList.items(entries, connectedOnly: false)
        XCTAssertEqual(all.map(\.deviceID), [phone, mac, air])
        XCTAssertEqual(DeviceList.items(entries, connectedOnly: false), all, "same input, same order")
        XCTAssertEqual(DeviceList.items(entries).map(\.deviceID), [phone, mac], "the list shows connected devices")
    }

    func testSelectingAOrB() {
        let items = DeviceList.items(three)
        XCTAssertEqual(DeviceList.reconcile(selected: phone, items: items), phone)
        XCTAssertEqual(DeviceList.reconcile(selected: mac, items: items), mac)
    }

    func testSelectedDeviceDisappears() {
        let items = DeviceList.items(three.filter { $0.deviceID != phone })
        XCTAssertNil(DeviceList.reconcile(selected: phone, items: items), "two remain: the selection is cleared, not reinterpreted")
        let lastOne = DeviceList.items([entry(mac, "Tomášův MacBook", .macos, .computer)])
        XCTAssertEqual(DeviceList.reconcile(selected: phone, items: lastOne), mac, "one remains: it is the only possible target")
    }

    func testAnotherDeviceRemainsUsableWhenOneDisconnects() {
        let afterDisconnect = DeviceList.items(three.filter { $0.deviceID != air })
        XCTAssertEqual(DeviceList.reconcile(selected: mac, items: afterDisconnect), mac)
        XCTAssertEqual(DeviceList.target(selected: mac, eligible: afterDisconnect.map(\.deviceID)), .device(mac))
    }

    func testReconnectDoesNotDuplicateTheEntry() {
        let offline = three.map { $0.deviceID == phone ? entry(phone, "S23 Ultra", .android, .phone, connected: false) : $0 }
        XCTAssertEqual(DeviceList.items(offline).count, 2)
        let back = DeviceList.items(three)
        XCTAssertEqual(back.count, 3)
        XCTAssertEqual(back.filter { $0.deviceID == phone }.count, 1)
    }

    func testProfileUpdateRefreshesThePresentation() {
        let before = DeviceList.items([entry(phone, "Phone", .unknown, .unknown)])
        XCTAssertEqual(before[0].detail, "")
        XCTAssertEqual(before[0].systemImage, "display")
        let after = DeviceList.items([entry(phone, "S23 Ultra", .android, .phone)])
        XCTAssertEqual(after[0].name, "S23 Ultra")
        XCTAssertEqual(after[0].detail, "Android · Phone")
        XCTAssertEqual(after[0].systemImage, "smartphone")
    }

    func testPingAndFindTargetsStayExplicit() {
        let eligible = [phone, mac]
        XCTAssertEqual(DeviceList.target(selected: mac, eligible: eligible), .device(mac))
        XCTAssertEqual(DeviceList.target(selected: nil, eligible: eligible), .choose(eligible), "no selection: ask, never guess")
        XCTAssertEqual(DeviceList.target(selected: air, eligible: eligible), .choose(eligible),
                       "a selected device the feature does not apply to is not silently replaced")
        XCTAssertEqual(DeviceList.target(selected: nil, eligible: [phone]), .device(phone))
    }

    func testNoActiveSessionFallback() {
        // The routed device is not an input: a routed-but-unselected device is never chosen when
        // several devices are eligible.
        let entries = three.map { $0.deviceID == mac ? entry(mac, "Tomášův MacBook", .macos, .computer, routed: true) : $0 }
        let eligible = DeviceList.items(entries).map(\.deviceID)
        XCTAssertEqual(DeviceList.target(selected: nil, eligible: eligible), .choose(eligible))
        XCTAssertNil(DeviceList.reconcile(selected: nil, items: DeviceList.items(entries)))
    }

    func testSelectionObjectReconcilesOnlyThroughTheModel() {
        let selection = DeviceSelection()
        selection.selectedDeviceID = phone
        selection.reconcile(with: DeviceList.items(three))
        XCTAssertEqual(selection.selectedDeviceID, phone)
        selection.reconcile(with: DeviceList.items(three.filter { $0.deviceID != phone }))
        XCTAssertNil(selection.selectedDeviceID)
    }

    // MARK: - MD-4b selected-device context (peer-centric)

    func testSingleDeviceIsBothSelectedAndRoutedSoLegacyFeaturesApply() {
        let items = DeviceList.items([entry(phone, "S23 Ultra", .android, .phone, routed: true)])
        let selected = DeviceList.reconcile(selected: nil, items: items)
        let context = SelectedDeviceContext.make(items: items, selectedDeviceID: selected, routedDeviceID: phone)
        XCTAssertEqual(context.selected?.deviceID, phone)
        XCTAssertTrue(context.legacyFeaturesApply, "one peer keeps today's full card")
        XCTAssertNil(context.legacyFeaturesUseOtherPeer)
    }

    func testSelectedAndRoutedCanDifferAndLegacyStateIsNotShownUnderTheSelectedPeer() {
        let items = DeviceList.items(three)
        let context = SelectedDeviceContext.make(items: items, selectedDeviceID: phone, routedDeviceID: mac)
        XCTAssertEqual(context.selected?.name, "S23 Ultra")
        XCTAssertFalse(context.legacyFeaturesApply, "MacBook's legacy state must never appear under the S23 header")
        XCTAssertEqual(context.legacyFeaturesUseOtherPeer?.name, "Tomášův MacBook")
    }

    func testSelectingTheRoutedPeerShowsItsLegacyState() {
        let context = SelectedDeviceContext.make(items: DeviceList.items(three), selectedDeviceID: mac, routedDeviceID: mac)
        XCTAssertTrue(context.legacyFeaturesApply)
        XCTAssertNil(context.legacyFeaturesUseOtherPeer)
    }

    func testNoSelectionIsNotReplacedByTheRoutedPeer() {
        let context = SelectedDeviceContext.make(items: DeviceList.items(three), selectedDeviceID: nil, routedDeviceID: mac)
        XCTAssertNil(context.selected, "the routed peer is never shown as the selected one")
        XCTAssertFalse(context.legacyFeaturesApply)
        XCTAssertEqual(context.legacyFeaturesUseOtherPeer?.deviceID, mac, "but where legacy features go is explained")
    }

    func testASelectedPeerThatDisconnectedIsNotShown() {
        let items = DeviceList.items(three.filter { $0.deviceID != phone })
        let context = SelectedDeviceContext.make(items: items, selectedDeviceID: phone, routedDeviceID: mac)
        XCTAssertNil(context.selected)
    }

    func testSelectionNeverChangesRouting() {
        // The context only reads both ids; choosing a peer leaves the routed id as it was.
        let routed = mac
        for selected in [phone, air, mac] {
            let context = SelectedDeviceContext.make(items: DeviceList.items(three), selectedDeviceID: selected, routedDeviceID: routed)
            XCTAssertEqual(context.routed?.deviceID, routed)
            XCTAssertEqual(context.selected?.deviceID, selected)
        }
    }

    func testABlockedDeviceStaysListedAndIsNeverSelected() {
        let entries = [entry(air, "Air", .macos, .computer, connected: false)]
        XCTAssertTrue(DeviceList.items(entries).isEmpty, "an offline device is not listed")
        let items = DeviceList.items(entries, blocked: [air])
        XCTAssertEqual(items.map(\.deviceID), [air])
        XCTAssertFalse(items[0].isConnected)
        XCTAssertEqual(items[0].statusText, "Not connected · couldn't confirm it's your device")
        XCTAssertNil(DeviceList.reconcile(selected: air, items: items))
        XCTAssertFalse(DeviceList.items([entry(air, "Air", .macos, .computer)], blocked: [air])[0].blocked,
                       "a connected device is not shown as blocked")
    }

    func testADeviceThatForgotThisMacStaysListedWithWhatToDo() {
        let items = DeviceList.items([entry(air, "Air", .macos, .computer, connected: false)], forgottenThere: [air])
        XCTAssertEqual(items.map(\.deviceID), [air])
        XCTAssertEqual(items[0].statusText, "May need to be paired again")
        XCTAssertTrue(items[0].isHint, "refused connections are a guess")
        XCTAssertTrue(items[0].attentionDetail(canRepair: true).hasSuffix("Otherwise, Telun keeps trying."))
    }

    /// TLS-30 (ux 2026-12-13): the fact names what to do on both devices; the guess says it may be nothing.
    func testTheForgottenCardSaysWhatToDoOnEachDevice() {
        let fact = DeviceList.items([entry(phone, "S23", .android, .phone, connected: false)], forgotThisMac: [phone])[0]
        XCTAssertFalse(fact.isHint)
        XCTAssertEqual(fact.attentionDetail(canRepair: true),
                       "S23 forgot this Mac, so it won't connect. To use them together again, click Re-pair S23…, then on S23 tap Scan pairing code.")
        XCTAssertEqual(fact.attentionDetail(canRepair: false), "S23 forgot this Mac, so it won't connect. Pair them again to use them together.")
    }

    func testADeviceThatSaidItForgotThisMacSaysSoAndNeedsAttention() {
        let items = DeviceList.items([entry(air, "Air", .macos, .computer, connected: false)], forgotThisMac: [air])
        XCTAssertEqual(items.map(\.deviceID), [air])
        XCTAssertTrue(items[0].forgotThisMac); XCTAssertTrue(items[0].forgottenThere)
        XCTAssertEqual(items[0].statusText, "Forgot this Mac")
        XCTAssertEqual(DeviceList.partition(items).attention.map(\.deviceID), [air])
        XCTAssertFalse(DeviceList.items([entry(air, "Air", .macos, .computer)], forgotThisMac: [air])[0].needsAttention,
                       "a connected device (it paired again) is not shown as having forgotten this Mac")
        let linked = DeviceList.items([entry(air, "Air", .macos, .computer, connected: false)], bluetoothLinked: [air], forgotThisMac: [air])
        XCTAssertFalse(linked[0].isConnected, "a BLE link (closing, or kept for a held player) does not hide that it forgot this Mac")
        XCTAssertEqual(DeviceList.partition(linked).attention.map(\.deviceID), [air])
    }

    func testADeviceThatLostItsOwnKeyStaysListedAndIsNeverConnected() {
        let items = DeviceList.items([entry(air, "Air", .macos, .computer, connected: false)], identityLostThere: [air])
        XCTAssertEqual(items.map(\.deviceID), [air])
        XCTAssertFalse(items[0].isConnected)
        XCTAssertEqual(items[0].statusText, "Waiting for Air")
        XCTAssertEqual(DeviceList.partition(items).attention.map(\.deviceID), [air])
    }
}
