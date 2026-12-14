import XCTest
@testable import BridgeyMac

/// Reskin: the panel card and the notch band say the same about a device.
final class DeviceBandTests: XCTestCase {
    private func device(connected: Bool = true, bluetoothOnly: Bool = false, battery: Metric<RemoteBatteryStatus> = .off,
                        forgottenThere: Bool = false) -> DeviceState {
        let item = DeviceListItem(deviceID: "p", name: "Galaxy S23", platform: .android, kind: .phone, isConnected: connected,
                                  bluetoothOnly: bluetoothOnly, forgottenThere: forgottenThere)
        return DeviceState(item: item, canRepair: false, isRouted: true, transport: nil, bluetoothNote: nil, battery: battery,
                           storage: .off, memory: .off, cpu: .off, temperature: .off, carriesLegacyFeatures: true,
                           commands: [], quickActionsTurnedOff: false)
    }

    func testOneLineForWiFiAndBluetoothWithBattery() {
        XCTAssertEqual(DeviceBand.statusLine(device(battery: .value(RemoteBatteryStatus(level: 78, isCharging: false)))),
                       "Wi\u{2011}Fi · secure · 78 %")
        XCTAssertEqual(DeviceBand.statusLine(device(bluetoothOnly: true, battery: .value(RemoteBatteryStatus(level: 40, isCharging: true)))),
                       "Bluetooth only · 40 % · charging")
        XCTAssertEqual(DeviceBand.statusLine(device()), "Wi\u{2011}Fi · secure")
        XCTAssertEqual(DeviceBand.statusLine(device(connected: false, forgottenThere: true)), "May need to be paired again")
    }

    /// TLS-30 (ux 2026-12-13): the collapsed notch names a device that said it forgot this Mac; a guess (refusals) stays out of it.
    func testTheCollapsedLineNamesOnlyADeviceThatSaidItForgotThisMac() {
        func item(_ name: String, forgot: Bool = false, hint: Bool = false) -> DeviceListItem {
            DeviceListItem(deviceID: name, name: name, platform: .android, kind: .phone, isConnected: false, forgottenThere: forgot || hint, forgotThisMac: forgot)
        }
        XCTAssertNil(DeviceBand.attentionLine([]))
        XCTAssertNil(DeviceBand.attentionLine([item("S23", hint: true)]), "a guess is not shown in the collapsed notch")
        XCTAssertEqual(DeviceBand.attentionLine([item("S23", forgot: true), item("Pixel", hint: true)]), "S23 forgot this Mac")
        XCTAssertEqual(DeviceBand.attentionLine([item("S23", forgot: true), item("Pixel", forgot: true)]), "2 need attention")
    }

    func testVoiceOverReadsOneSentence() {
        XCTAssertEqual(DeviceBand.accessibilityLabel(device(battery: .value(RemoteBatteryStatus(level: 78, isCharging: false)))),
                       "Galaxy S23, Wi-Fi, secure, battery 78 percent")
    }

    func testTheHeaderDotSaysHowManyAreConnected() {
        XCTAssertEqual(DeviceBand.status(connected: 0, attention: false, connecting: false).0, .notConnected)
        // ux 2026-12-13: another connected device does not hide one that needs the user.
        XCTAssertEqual(DeviceBand.status(connected: 1, attention: true, connecting: false).1, "Connected · needs attention")
        XCTAssertEqual(DeviceBand.status(connected: 2, attention: true, connecting: false).1, "2 connected · needs attention")
        XCTAssertEqual(DeviceBand.status(connected: 1, attention: true, connecting: false).0, .connected)
        XCTAssertEqual(DeviceBand.status(connected: 2, attention: false, connecting: false).1, "2 connected")
        XCTAssertEqual(DeviceBand.status(connected: 0, attention: true, connecting: true).0, .attention)
        XCTAssertEqual(DeviceBand.status(connected: 0, attention: false, connecting: true).0, .connecting)
    }

    func testEveryCommandNamesItsDeviceForVoiceOver() {
        for command in DeviceCommand.allCases where command != .callFromClipboard {
            XCTAssertTrue(command.look(deviceName: "Galaxy S23").help.contains("Galaxy S23"), "\(command)")
        }
    }
}
