import XCTest
@testable import BridgeyMac

/// File drop POC: which devices a dropped file can go to, and where the corner circles sit.
final class FileDropTests: XCTestCase {
    private func device(_ id: String, bluetoothOnly: Bool = false, files: Bool = true) -> DeviceState {
        let item = DeviceListItem(deviceID: id, name: id.uppercased(), platform: .android, kind: .phone, isConnected: true, bluetoothOnly: bluetoothOnly)
        return DeviceState(item: item, canRepair: false, isRouted: false, transport: nil, bluetoothNote: nil, battery: .off,
                           storage: .off, memory: .off, cpu: .off, temperature: .off, carriesLegacyFeatures: false,
                           commands: files ? [.clipboard, .sendFiles] : [.clipboard], quickActionsTurnedOff: false)
    }

    func testOnlyWiFiDevicesThatTakeFilesAreDropTargets() {
        var state = AppState()
        state.devices = [device("a"), device("b", bluetoothOnly: true), device("c", files: false)]
        XCTAssertEqual(FileDropTargets.eligible(state).map(\.id), ["a"])
    }

    func testTheNotchSendsToTheSelectedDeviceOrTheOnlyOneNeverAGuess() {
        var state = AppState()
        state.devices = [device("a"), device("d")]
        XCTAssertEqual(FileDropTargets.notchTarget(state, selectedDeviceID: "d")?.id, "d")
        XCTAssertNil(FileDropTargets.notchTarget(state, selectedDeviceID: nil), "two phones, none selected: no target")
        state.devices = [device("a")]
        XCTAssertEqual(FileDropTargets.notchTarget(state, selectedDeviceID: nil)?.id, "a")
    }

    func testCornerCirclesStackUpFromTheCornerClearOfTheEdges() {
        let visible = CGRect(x: 0, y: 80, width: 1440, height: 820) // a Dock at the bottom
        let first = DropCorner.bottomRight.frame(index: 0, in: visible, size: 56)
        XCTAssertEqual(first.maxX, 1428)
        XCTAssertEqual(first.minY, 92, "above the Dock, not in the Hot Corner")
        XCTAssertEqual(DropCorner.bottomRight.frame(index: 1, in: visible, size: 56).minY, 158)
        XCTAssertEqual(DropCorner.bottomLeft.frame(index: 0, in: visible, size: 56).minX, 12)
    }
}
