import XCTest
@testable import BridgeyMac

/// L-1: the marker of a pin written at Accept and not yet confirmed by `pair.done`. The coordinator's start removes the pin of a
/// marker it finds (rollbackPinUnconfirmedBeforeRestart), so the marker must survive a new instance and must be gone after clear().
final class UnconfirmedTlsPinTests: XCTestCase {
    private func freshDefaults() -> (UserDefaults, String) {
        let suite = "UnconfirmedTlsPinTests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: suite)!, suite)
    }

    func testNothingIsMarkedByDefault() {
        let (defaults, suite) = freshDefaults(); defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(UnconfirmedTlsPin(defaults: defaults).deviceID)
    }

    func testTheMarkerSurvivesANewInstanceLikeARestart() {
        let (defaults, suite) = freshDefaults(); defer { defaults.removePersistentDomain(forName: suite) }
        UnconfirmedTlsPin(defaults: defaults).mark("6c1f0d3e-0000-4000-8000-000000000001")
        XCTAssertEqual(UnconfirmedTlsPin(defaults: defaults).deviceID, "6c1f0d3e-0000-4000-8000-000000000001",
                       "a crash between Accept and pair.done must leave the marker for the next start")
    }

    func testClearRemovesTheMarker() {
        let (defaults, suite) = freshDefaults(); defer { defaults.removePersistentDomain(forName: suite) }
        let pin = UnconfirmedTlsPin(defaults: defaults)
        pin.mark("6c1f0d3e-0000-4000-8000-000000000001")
        pin.clear()
        XCTAssertNil(pin.deviceID)
        XCTAssertNil(UnconfirmedTlsPin(defaults: defaults).deviceID)
    }

    func testANewPairingReplacesTheMarker() {
        let (defaults, suite) = freshDefaults(); defer { defaults.removePersistentDomain(forName: suite) }
        let pin = UnconfirmedTlsPin(defaults: defaults)
        pin.mark("6c1f0d3e-0000-4000-8000-000000000001")
        pin.mark("6c1f0d3e-0000-4000-8000-000000000002")
        XCTAssertEqual(pin.deviceID, "6c1f0d3e-0000-4000-8000-000000000002")
    }

    func testAMarkerThatIsNotAUUIDIsIgnored() {
        let (defaults, suite) = freshDefaults(); defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("not a device id; rm -rf", forKey: UnconfirmedTlsPin.key)
        XCTAssertNil(UnconfirmedTlsPin(defaults: defaults).deviceID, "the defaults are user-writable: only a UUID reaches Forget")
    }

    func testClearIfDeviceIDOnlyClearsItsOwnMarker() {
        let (defaults, suite) = freshDefaults(); defer { defaults.removePersistentDomain(forName: suite) }
        let pin = UnconfirmedTlsPin(defaults: defaults)
        pin.mark("6c1f0d3e-0000-4000-8000-000000000001")
        pin.clear(ifDeviceID: "6c1f0d3e-0000-4000-8000-000000000002")
        XCTAssertEqual(pin.deviceID, "6c1f0d3e-0000-4000-8000-000000000001", "another device's rollback must not clear it")
        pin.clear(ifDeviceID: "6c1f0d3e-0000-4000-8000-000000000001")
        XCTAssertNil(pin.deviceID)
    }

    /// N1 of the security review: a Forget that did not begin leaves the marker, so the next start tries again.
    func testTheMarkerStaysWhenForgetDidNotStart() {
        XCTAssertFalse(UnconfirmedTlsPin.mayClear(after: .notStarted))
        XCTAssertTrue(UnconfirmedTlsPin.mayClear(after: .completed))
        XCTAssertTrue(UnconfirmedTlsPin.mayClear(after: .incomplete), "an incomplete Forget is finished from the revocation ledger at the next start")
    }
}
