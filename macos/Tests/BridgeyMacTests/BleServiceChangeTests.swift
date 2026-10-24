import XCTest
@testable import BridgeyMac

/// "Service Changed" from the phone: only a change touching Bridgey's own GATT service ends the link.
final class BleServiceChangeTests: XCTestCase {
    private let bridgey = BleWire.serviceUUID
    /// As CoreBluetooth reports it (`CBUUID.uuidString` is upper case).
    private var bridgeyUpper: String { bridgey.uppercased() }
    private let spotify = "3E1D50CD-7E3E-427D-8E1C-B78AA87FE624" // the service added in the 2026-10-24 stall
    private let battery = "180F"

    func testBridgeysServiceInvalidatedOnALinkClosesItWithItsOwnReason() {
        XCTAssertEqual(BleServiceChange.decide(invalidatedServiceUUIDs: [bridgeyUpper], isAttempt: false), .closeLink)
        XCTAssertEqual(BleServiceChange.reason, "gatt_services_changed")
    }

    func testAFullRangeChangeListingSeveralServicesIncludingBridgeysClosesTheLink() {
        // Android reports [0x0001;0xffff]: every service of the phone is invalidated at once.
        XCTAssertEqual(BleServiceChange.decide(invalidatedServiceUUIDs: [battery, spotify, bridgeyUpper], isAttempt: false), .closeLink)
    }

    func testDuringSetupTheAttemptEndsInsteadOfWaitingForItsTimeout() {
        XCTAssertEqual(BleServiceChange.decide(invalidatedServiceUUIDs: [bridgeyUpper], isAttempt: true), .failAttempt)
    }

    func testAnUnrelatedServiceChangingLeavesTheLinkAlone() {
        XCTAssertEqual(BleServiceChange.decide(invalidatedServiceUUIDs: [spotify], isAttempt: false), .ignore)
        XCTAssertEqual(BleServiceChange.decide(invalidatedServiceUUIDs: [spotify, battery], isAttempt: true), .ignore)
        XCTAssertEqual(BleServiceChange.decide(invalidatedServiceUUIDs: [], isAttempt: false), .ignore)
    }

    func testTheUuidMatchIgnoresCase() {
        XCTAssertEqual(BleServiceChange.decide(invalidatedServiceUUIDs: [bridgey.lowercased()], isAttempt: false), .closeLink)
        XCTAssertEqual(BleServiceChange.decide(invalidatedServiceUUIDs: [bridgey.replacingOccurrences(of: "8f70", with: "8f71").uppercased()],
                                               isAttempt: false), .ignore, "a different service, not a prefix match")
    }
}
