import XCTest
@testable import TelunMac

/// Phase 2 state model (docs/ui-state-model.md): the projector shows exactly what the core says.
final class AppStateProjectorTests: XCTestCase {
    private let phone = "10000000-0000-4000-8000-00000000000a"
    private let tablet = "30000000-0000-4000-8000-00000000000c"

    private func entry(_ id: String, _ name: String, connected: Bool = true, routed: Bool = false) -> DeviceDirectoryEntry {
        DeviceDirectoryEntry(deviceID: id, name: name, isTrusted: true, connection: connected ? .connected : .offline,
                             capabilities: connected ? ["battery": true] : nil,
                             platform: .android, kind: .phone, isRouted: routed)
    }

    private func peer(_ name: String, id: String?) -> DiscoveredPeer {
        DiscoveredPeer(serviceName: name, deviceIDHint: id, deviceNameHint: name, platformHint: "android",
                       deviceTypeHint: "phone", protocolVersionHint: 1, host: "\(name).local.", port: 4000)
    }

    func testNothingConnectedIsReadyOnTheLocalNetwork() {
        let state = AppStateProjector.project(CoreSnapshot())
        XCTAssertEqual(state.devices, [])
        XCTAssertFalse(state.summary.isConnected)
        XCTAssertEqual(state.summary.headerSubtitle, "Ready on your local network")
        XCTAssertEqual(state.summary.menuBarSymbol, "link.circle")
    }

    func testATcpSessionIsConnectedSecurely() {
        var core = CoreSnapshot()
        core.directory = [entry(phone, "S23", routed: true)]
        core.pairingState = .connected(deviceID: phone, peerName: "S23")
        let state = AppStateProjector.project(core)
        XCTAssertEqual(state.connectedDevices.map(\.id), [phone])
        XCTAssertEqual(state.routedDeviceID, phone)
        XCTAssertEqual(state.pairingFlow, .idle, "a connected session is a device, not a pairing flow")
        XCTAssertEqual(state.summary.headerSubtitle, "Connected securely")
        XCTAssertEqual(state.summary.menuBarSymbol, "link.circle.fill")
        XCTAssertNil(state.devices[0].bluetoothNote)
    }

    func testABluetoothOnlyPhoneStaysConnectedWithItsNote() {
        var core = CoreSnapshot()
        core.directory = [entry(phone, "S23", connected: false)]
        core.keptWithoutSession = [phone]
        core.bleLinked = [phone]
        let unknown = AppStateProjector.project(core)
        XCTAssertTrue(unknown.devices[0].item.bluetoothOnly)
        XCTAssertEqual(unknown.summary.headerSubtitle, "Connected over Bluetooth")
        XCTAssertEqual(unknown.summary.menuBarSymbol, "link.circle.fill")
        XCTAssertEqual(unknown.devices[0].bluetoothNote, bluetoothOnlyNote(capabilitiesKnown: false))
        core.linkCapabilitiesKnown = [phone]
        XCTAssertEqual(AppStateProjector.project(core).devices[0].bluetoothNote, bluetoothOnlyNote(capabilitiesKnown: true))
    }

    func testAHeldPlayerWithoutAnyPathIsPhoneUnreachable() {
        var core = CoreSnapshot()
        core.directory = [entry(phone, "S23", connected: false)]
        core.keptWithoutSession = [phone]
        core.mediaUnreachable = phone
        XCTAssertEqual(AppStateProjector.project(core).summary.headerSubtitle, "Phone unreachable")
        core.bleLinked = [phone]
        XCTAssertEqual(AppStateProjector.project(core).summary.headerSubtitle, "Connected over Bluetooth")
    }

    func testDevicesThatNeedAttentionAreNeverConnected() {
        var core = CoreSnapshot()
        core.directory = [entry(phone, "S23", connected: false), entry(tablet, "Tab", connected: false)]
        core.forgottenThere = [phone]
        core.blocked = [tablet]
        core.repairable = [phone]
        let state = AppStateProjector.project(core)
        XCTAssertEqual(state.connectedDevices, [])
        XCTAssertEqual(Set(state.attentionDevices.map(\.id)), [phone, tablet])
        XCTAssertEqual(state.device(phone)?.canRepair, true)
        XCTAssertEqual(state.device(tablet)?.canRepair, false)
        XCTAssertEqual(state.summary.headerSubtitle, "Not connected · 2 devices need attention")
        XCTAssertFalse(state.summary.isConnected)
    }

    func testLostMacIdentityOverridesTheSubtitle() {
        var core = CoreSnapshot()
        core.directory = [entry(phone, "S23")]
        core.identityRecovery = .lost
        let state = AppStateProjector.project(core)
        XCTAssertEqual(state.identityRecovery, .lost)
        XCTAssertEqual(state.summary.headerSubtitle, "Not connected · action needed on this Mac")
    }

    func testTelemetryIsOffWaitingOrAValue() {
        var core = CoreSnapshot()
        core.directory = [entry(phone, "S23")]
        core.telemetryAllowed = [phone: [.battery, .storage]]
        core.telemetry.update(phone) { $0.battery = RemoteBatteryStatus(level: 80, isCharging: false) }
        let device = AppStateProjector.project(core).devices[0]
        XCTAssertEqual(device.battery, .value(RemoteBatteryStatus(level: 80, isCharging: false)))
        XCTAssertEqual(device.storage, .waiting)
        XCTAssertEqual(device.memory, .off)
        XCTAssertEqual(device.cpu, .off)
    }

    func testAValueThatIsNoLongerAllowedIsNotShown() {
        var core = CoreSnapshot()
        core.directory = [entry(phone, "S23")]
        core.telemetry.update(phone) { $0.battery = RemoteBatteryStatus(level: 80, isCharging: false) }
        XCTAssertEqual(AppStateProjector.project(core).devices[0].battery, .off)
    }

    func testConnectionLinesOnlyWhileBluetoothRuns() {
        var core = CoreSnapshot()
        core.directory = [entry(phone, "S23")]
        let line = DeviceConnectionStatus.Line(text: "Local network: connected", tone: .normal)
        core.transport = [phone: DeviceConnectionStatus(path: .tcp, tcp: line, ble: nil, media: nil, reachable: "reachable")]
        XCTAssertNil(AppStateProjector.project(core).devices[0].transport)
        core.bleTransportRunning = true
        XCTAssertEqual(AppStateProjector.project(core).devices[0].transport?.tcp, line)
    }

    func testPairingFlowAndAttentionLists() {
        var core = CoreSnapshot()
        core.pairingState = .connecting("S23")
        core.devicesToPairAgain = ["S23"]
        core.stillPairedThere = [tablet: "Tab", phone: "S23"]
        let state = AppStateProjector.project(core)
        XCTAssertEqual(state.pairingFlow, .connecting(peerName: "S23"))
        XCTAssertEqual(state.devicesToPairAgain, ["S23"])
        XCTAssertEqual(state.stillPairedThere.map(\.deviceID), [phone, tablet], "sorted by deviceID")
    }

    func testNearbyHidesDevicesAlreadyListed() {
        var core = CoreSnapshot()
        core.directory = [entry(phone, "S23")]
        core.discovered = [peer("S23", id: phone), peer("Pixel", id: nil), peer("Tab", id: tablet)]
        XCTAssertEqual(AppStateProjector.project(core).nearby.map(\.deviceNameHint), ["Pixel", "Tab"])
    }

    func testAFileTransferShowsInTheMenuBar() {
        var core = CoreSnapshot()
        core.fileTransferActive = true
        XCTAssertEqual(AppStateProjector.project(core).summary.menuBarSymbol, "arrow.up.arrow.down.circle.fill")
    }

    // MARK: - Step 2: the card's commands

    func testWebcamIsALabsButtonThatTurnsIntoStopWhileItWaitsOrRuns() {
        let phone = "phone-1"
        var core = CoreSnapshot()
        core.directory = [entry(phone, "S23", routed: true)]
        XCTAssertFalse(AppStateProjector.project(core).devices[0].commands.contains(.webcam), "Labs: off by default")
        core.webcamEnabled = true
        XCTAssertTrue(AppStateProjector.project(core).devices[0].commands.contains(.webcam))
        core.webcamActive = [phone]
        let commands = AppStateProjector.project(core).devices[0].commands
        XCTAssertTrue(commands.contains(.stopWebcam))
        XCTAssertFalse(commands.contains(.webcam))
    }

    func testScreenButtonFollowsTheScreenSharingSwitchOfThisMac() {
        var core = CoreSnapshot()
        core.directory = [entry(phone, "S23", routed: true)]
        XCTAssertTrue(AppStateProjector.project(core).devices[0].commands.contains(.screenShare), "on by default")
        core.screenShareEnabled = false
        XCTAssertFalse(AppStateProjector.project(core).devices[0].commands.contains(.screenShare))
    }

    func testTheRoutedPhoneShowsItsOfferedCommandsInCardOrder() {
        var core = CoreSnapshot()
        core.directory = [entry(phone, "S23", routed: true)]
        core.targets = [.clipboard: [phone], .files: [phone], .findDevice: [phone], .ping: [phone], .linkToPhone: [phone]]
        core.callsAvailable = true
        let device = AppStateProjector.project(core).devices[0]
        XCTAssertTrue(device.carriesLegacyFeatures)
        XCTAssertEqual(device.commands, [.clipboard, .sendFiles, .ring, .ping, .callFromClipboard, .linkToPhone, .screenShare])
        XCTAssertFalse(device.quickActionsTurnedOff)
    }

    func testANonRoutedPhoneGetsNoLegacyCommands() {
        var core = CoreSnapshot()
        core.directory = [entry(phone, "S23", routed: false), entry(tablet, "Tab", routed: true)]
        core.targets = [.clipboard: [phone, tablet]]
        core.callsAvailable = true
        let device = AppStateProjector.project(core).device(phone)!
        XCTAssertFalse(device.carriesLegacyFeatures)
        XCTAssertEqual(device.commands, [.clipboard])
        XCTAssertFalse(device.quickActionsTurnedOff, "the hint is for the legacy card only")
    }

    func testRingingShowsStopInsteadOfRing() {
        var core = CoreSnapshot()
        core.directory = [entry(phone, "S23")]
        core.targets = [.findDevice: [phone]]
        core.ringing = [phone]
        XCTAssertEqual(AppStateProjector.project(core).devices[0].commands, [.stopRing])
    }

    func testABluetoothOnlyPhoneKeepsWhatItTookInItsLastSession() {
        var core = CoreSnapshot()
        core.directory = [entry(phone, "S23", connected: false)]
        core.keptWithoutSession = [phone]
        core.targets = [.clipboard: [phone]]
        core.shownOnCard = [phone: [.files, .ping]]
        let device = AppStateProjector.project(core).devices[0]
        XCTAssertTrue(device.carriesLegacyFeatures)
        XCTAssertEqual(device.commands, [.clipboard, .sendFiles, .ping, .screenShare])
    }

    func testShownOnCardAloneDoesNotOfferToAConnectedPhone() {
        var core = CoreSnapshot()
        core.directory = [entry(phone, "S23", routed: true)]
        core.shownOnCard = [phone: [.files]]
        let device = AppStateProjector.project(core).devices[0]
        XCTAssertEqual(device.commands, [.screenShare])
        XCTAssertTrue(device.quickActionsTurnedOff)
    }

    // MARK: - Step 3: notifications, transfers, call, ringing, notices

    func testTheNotificationPromptOnlyWhileWantedAndNotAuthorized() {
        var core = CoreSnapshot()
        XCTAssertNil(AppStateProjector.project(core).notificationPrompt, "feature off: no prompt")
        core.notificationsAvailable = true
        XCTAssertEqual(AppStateProjector.project(core).notificationPrompt, .enable)
        core.notificationPermissionDetermined = true
        XCTAssertEqual(AppStateProjector.project(core).notificationPrompt, .openSettings)
        core.notificationsAuthorized = true
        XCTAssertNil(AppStateProjector.project(core).notificationPrompt)
    }

    func testTransfersCallRingingAndNoticesPassThrough() {
        var core = CoreSnapshot()
        core.fileTransferCount = 2
        core.fileTransferActive = true
        core.macRinging = true
        core.notices = CardNotices(clipboard: "Delivered", ping: nil, call: "Calling…")
        let state = AppStateProjector.project(core)
        XCTAssertEqual(state.fileTransferCount, 2)
        XCTAssertTrue(state.fileTransferActive)
        XCTAssertTrue(state.macRinging)
        XCTAssertNil(state.remoteCall)
        XCTAssertEqual(state.notices, CardNotices(clipboard: "Delivered", ping: nil, call: "Calling…"))
    }

    /// PROD-30: a failed send reaches the card of the device it was for.
    func testFileSendFailurePassesThroughWithItsDevice() {
        var core = CoreSnapshot()
        let failure = FileSendFailure(deviceID: "phone-b", text: "File transfer is turned off on Huawei")
        core.notices = CardNotices(clipboard: nil, ping: nil, call: nil, files: failure)
        XCTAssertEqual(AppStateProjector.project(core).notices.files, failure)
    }

    // MARK: - Step 4: Settings

    func testPairedDevicesCarryRepairMacPinAndRemoteGrantsOfTheSession() {
        var core = CoreSnapshot()
        core.trustedDevices = [TrustedDeviceInfo(id: phone, name: "S23"), TrustedDeviceInfo(id: tablet, name: "Air")]
        core.repairable = [phone]
        core.macPins = [tablet]
        core.pairingState = .connected(deviceID: phone, peerName: "S23")
        core.remoteFeatures = [.clipboard: false, .battery: true]
        let state = AppStateProjector.project(core)
        XCTAssertEqual(state.pairedDevices.map(\.id), [phone, tablet])
        XCTAssertEqual(state.pairedDevices[0].canRepair, true)
        XCTAssertEqual(state.pairedDevices[0].offRemotely, [.clipboard])
        XCTAssertEqual(state.pairedDevices[1].isMacPin, true)
        XCTAssertEqual(state.pairedDevices[1].offRemotely, [], "remote grants belong to the connected session only")
    }
}
