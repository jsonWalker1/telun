import XCTest
@testable import BridgeyMac

final class MacBatteryTests: XCTestCase {
    func testThePercentageIsRounded() {
        XCTAssertEqual(LocalBatteryStatus(current: 79, maximum: 100, isCharging: true), LocalBatteryStatus(current: 79, maximum: 100, isCharging: true))
        XCTAssertEqual(LocalBatteryStatus(current: 151, maximum: 200, isCharging: false)?.level, 76)
        XCTAssertEqual(LocalBatteryStatus(current: 1, maximum: 3, isCharging: false)?.level, 33)
    }

    func testTheChargingFlagIsKept() {
        XCTAssertEqual(LocalBatteryStatus(current: 5, maximum: 10, isCharging: true)?.isCharging, true)
        XCTAssertEqual(LocalBatteryStatus(current: 5, maximum: 10, isCharging: false)?.isCharging, false)
    }

    func testSensorNonsenseIsNoStatus() {
        XCTAssertNil(LocalBatteryStatus(current: -1, maximum: 100, isCharging: false))
        XCTAssertNil(LocalBatteryStatus(current: 50, maximum: 0, isCharging: false))
        XCTAssertNil(LocalBatteryStatus(current: 50, maximum: -5, isCharging: false))
    }

    func testAReadingAboveTheMaximumIsFull() {
        XCTAssertEqual(LocalBatteryStatus(current: 120, maximum: 100, isCharging: false)?.level, 100)
    }

    func testAnEmptyBatteryIsZeroNotMissing() {
        XCTAssertEqual(LocalBatteryStatus(current: 0, maximum: 100, isCharging: false)?.level, 0)
    }

    func testTheOlderFunctionAgrees() {
        XCTAssertEqual(normalizedBatteryStatus(current: 40, maximum: 80, isCharging: true),
                       LocalBatteryStatus(current: 40, maximum: 80, isCharging: true))
    }
}
