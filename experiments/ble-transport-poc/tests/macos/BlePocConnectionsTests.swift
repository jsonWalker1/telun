#if DEBUG
import XCTest
@testable import BridgeyMac

/// Stale CoreBluetooth connections after sleep/wake (pure; fake peripherals, no CoreBluetooth).
final class BlePocConnectionsTests: XCTestCase {
    private final class FakePeripheral { let id = UUID() }

    func testAStaleDidConnectFromAnOlderAttemptIsCancelledNotIgnored() {
        let book = BleConnectionBook<FakePeripheral>()
        let beforeSleep = FakePeripheral()
        book.beginAttempt(generation: 1)
        XCTAssertTrue(book.adopt(id: beforeSleep.id, handle: beforeSleep, generation: 1))
        // Sleep: the attempt is abandoned; its peripheral stays retained (cannot cancel while off).
        book.beginAttempt(generation: 2)
        let afterWake = FakePeripheral()
        XCTAssertTrue(book.adopt(id: afterWake.id, handle: afterWake, generation: 2))
        XCTAssertEqual(book.connectDecision(id: beforeSleep.id), .cancelStale)
        XCTAssertEqual(book.connectDecision(id: afterWake.id), .proceed)
    }

    func testPeripheralsDroppedWhileTheRadioWasOffAreCancelledBeforeTheNextAttempt() {
        let book = BleConnectionBook<FakePeripheral>()
        let pending = FakePeripheral()
        book.beginAttempt(generation: 1)
        XCTAssertTrue(book.adopt(id: pending.id, handle: pending, generation: 1))
        book.beginAttempt(generation: -1) // attempt aborted while powered off: nothing cancellable yet
        XCTAssertEqual(book.retainedCount, 1, "kept until it can be cancelled")
        book.beginAttempt(generation: 2) // radio back
        let stale = book.takeStale()
        XCTAssertTrue(stale.first === pending)
        XCTAssertEqual(book.retainedCount, 0)
    }

    func testACallbackAfterTheAttemptWasCancelledOrTheRunnerStoppedIsStale() {
        let book = BleConnectionBook<FakePeripheral>()
        let p = FakePeripheral()
        book.beginAttempt(generation: 1)
        XCTAssertTrue(book.adopt(id: p.id, handle: p, generation: 1))
        _ = book.endAttempt() // timeout or stop
        XCTAssertEqual(book.connectDecision(id: p.id), .cancelStale)
        XCTAssertFalse(book.forget(id: p.id), "a late disconnect is not the current link")
        XCTAssertFalse(book.adopt(id: p.id, handle: p, generation: 1), "a late discovery of the old attempt is refused")
    }

    func testAtMostOneActiveAttemptPeripheral() {
        let book = BleConnectionBook<FakePeripheral>()
        book.beginAttempt(generation: 7)
        let first = FakePeripheral()
        let second = FakePeripheral()
        XCTAssertTrue(book.adopt(id: first.id, handle: first, generation: 7))
        XCTAssertFalse(book.adopt(id: second.id, handle: second, generation: 7))
        XCTAssertFalse(book.adopt(id: second.id, handle: second, generation: 6))
        XCTAssertEqual(book.current?.id, first.id)
    }

    func testSystemLevelConnectionsOtherThanTheCurrentOneAreCancelled() {
        let book = BleConnectionBook<FakePeripheral>()
        let ours = FakePeripheral()
        let orphan = FakePeripheral()
        book.beginAttempt(generation: 1)
        XCTAssertTrue(book.adopt(id: ours.id, handle: ours, generation: 1))
        let cancel = book.systemConnected([(id: ours.id, handle: ours), (id: orphan.id, handle: orphan)])
        XCTAssertEqual(cancel.count, 1)
        XCTAssertTrue(cancel.first === orphan)
    }

    func testTheManagerIsRecreatedOnlyAfterRepeatedStallsAndAtMostMaxResetsTimes() {
        var policy = BleCentralResetPolicy(threshold: 3, maxResets: 2)
        XCTAssertFalse(policy.record(.stalledAfterDiscovery))
        XCTAssertFalse(policy.record(.stalledAfterDiscovery))
        XCTAssertTrue(policy.record(.stalledAfterDiscovery), "third stall in a row")
        XCTAssertFalse(policy.record(.stalledAfterDiscovery))
        XCTAssertFalse(policy.record(.stalledAfterDiscovery))
        XCTAssertTrue(policy.record(.stalledAfterDiscovery), "second reset")
        for _ in 0..<10 { XCTAssertFalse(policy.record(.stalledAfterDiscovery), "no endless resets") }
        XCTAssertEqual(policy.resets, 2)
    }

    func testAnAbsentPhoneOrASuccessNeverTriggersAReset() {
        var policy = BleCentralResetPolicy(threshold: 3, maxResets: 3)
        for _ in 0..<10 { XCTAssertFalse(policy.record(.notDiscovered)) }
        XCTAssertFalse(policy.record(.stalledAfterDiscovery))
        XCTAssertFalse(policy.record(.stalledAfterDiscovery))
        XCTAssertFalse(policy.record(.connected)) // a success clears the streak
        XCTAssertFalse(policy.record(.stalledAfterDiscovery))
        XCTAssertFalse(policy.record(.stalledAfterDiscovery))
        XCTAssertEqual(policy.resets, 0)
    }
}
#endif
