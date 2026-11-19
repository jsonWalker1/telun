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
        XCTAssertEqual(DeviceBand.statusLine(device(connected: false, forgottenThere: true)), "Needs to be paired again")
    }

    func testVoiceOverReadsOneSentence() {
        XCTAssertEqual(DeviceBand.accessibilityLabel(device(battery: .value(RemoteBatteryStatus(level: 78, isCharging: false)))),
                       "Galaxy S23, Wi-Fi, secure, battery 78 percent")
    }

    func testTheHeaderDotSaysHowManyAreConnected() {
        XCTAssertEqual(DeviceBand.status(connected: 0, attention: false, connecting: false).0, .notConnected)
        XCTAssertEqual(DeviceBand.status(connected: 1, attention: true, connecting: false).1, "Connected")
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
