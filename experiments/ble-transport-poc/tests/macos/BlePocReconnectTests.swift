#if DEBUG
import XCTest
@testable import BridgeyMac

/// Phase A1: BLE auto-reconnect state machine (pure; a manual scheduler, no CoreBluetooth).
final class BlePocReconnectTests: XCTestCase {
    private final class Clock {
        var timers: [(id: Int, delay: TimeInterval, work: () -> Void)] = []
        var cancelled: Set<Int> = []
        private var next = 0
        func schedule(_ delay: TimeInterval, _ work: @escaping () -> Void) -> () -> Void {
            next += 1
            let id = next
            timers.append((id, delay, work))
            return { [weak self] in self?.cancelled.insert(id) }
        }
        var live: [(id: Int, delay: TimeInterval, work: () -> Void)] { timers.filter { !cancelled.contains($0.id) } }
        /// Fires the oldest live timer (as the real queue would).
        func fireNext() {
            guard let timer = live.first else { return XCTFail("no live timer") }
            cancelled.insert(timer.id)
            timer.work()
        }
        /// Fires a timer even if it was cancelled (a late DispatchWorkItem): it must do nothing.
        func fireRaw(_ id: Int) { timers.first { $0.id == id }?.work() }
    }

    private var clock = Clock()
    private var attempts: [Int] = []
    private var aborts: [Int] = []
    private var events: [String] = []

    private func make(timeout: TimeInterval = 20) -> BleReconnectController {
        clock = Clock()
        attempts = []; aborts = []; events = []
        let c = BleReconnectController(attemptTimeout: timeout, schedule: clock.schedule)
        c.onAttempt = { [unowned self] in self.attempts.append($0) }
        c.onAbort = { [unowned self] in self.aborts.append($0) }
        c.onEvent = { [unowned self] event, _ in self.events.append(event) }
        return c
    }

    private func connectedController() -> (BleReconnectController, Int) {
        let c = make()
        c.bluetoothAvailable(true)
        c.start()
        let g = attempts.last!
        XCTAssertTrue(c.connected(generation: g))
        return (c, g)
    }

    func testADisconnectionSchedulesAReconnectWithTheExistingBackoff() {
        let (c, g) = connectedController()
        XCTAssertTrue(c.disconnected(generation: g, reason: "disconnected"))
        XCTAssertEqual(c.state, .backoff(failures: 1))
        XCTAssertEqual(clock.live.last?.delay, reconnectDelay(attempt: 0))
        clock.fireNext()
        XCTAssertEqual(attempts.count, 2)
        if case .connecting = c.state {} else { XCTFail("expected connecting") }
    }

    func testBackoffGrowsAndIsCappedAt30Seconds() {
        let c = make()
        c.bluetoothAvailable(true)
        c.start()
        var delays: [TimeInterval] = []
        for _ in 0..<8 {
            XCTAssertTrue(c.failed(generation: attempts.last!, reason: "connect_failed"))
            delays.append(clock.live.last!.delay)
            clock.fireNext()
        }
        XCTAssertEqual(delays, [1, 2, 4, 8, 16, 30, 30, 30])
    }

    func testSuccessCancelsPendingTimersAndResetsTheBackoff() {
        let c = make()
        c.bluetoothAvailable(true)
        c.start()
        let timeoutTimer = clock.live.last!.id
        XCTAssertTrue(c.connected(generation: attempts.last!))
        XCTAssertTrue(clock.live.isEmpty, "the attempt timeout is cancelled")
        clock.fireRaw(timeoutTimer) // a late timer does nothing
        XCTAssertEqual(aborts, [])
        XCTAssertEqual(c.failures, 0)
        XCTAssertEqual(events.last, "connected")
    }

    func testNoDuplicateConcurrentAttempts() {
        let c = make()
        c.bluetoothAvailable(true)
        c.start()
        c.start()
        c.bluetoothAvailable(true)
        XCTAssertEqual(attempts.count, 1)
        // A second disconnect for the same link while already in backoff is ignored.
        XCTAssertTrue(c.failed(generation: attempts[0], reason: "connect_failed"))
        XCTAssertFalse(c.disconnected(generation: attempts[0], reason: "disconnected"))
        XCTAssertEqual(clock.live.count, 1)
    }

    func testExplicitStopCancelsTheReconnect() {
        let (c, g) = connectedController()
        XCTAssertTrue(c.disconnected(generation: g, reason: "disconnected"))
        let retry = clock.live.last!.id
        c.stop()
        XCTAssertEqual(c.state, .stopped)
        clock.fireRaw(retry)
        XCTAssertEqual(attempts.count, 1)
        XCTAssertEqual(events.last, "reconnect_stopped")
    }

    func testBluetoothUnavailableWaitsWithoutRetryingAndResumesOnce() {
        let (c, _) = connectedController()
        c.bluetoothAvailable(false)
        XCTAssertEqual(c.state, .waitingForBluetooth)
        XCTAssertTrue(clock.live.isEmpty, "no retry loop while the radio is off")
        c.bluetoothAvailable(false)
        XCTAssertTrue(clock.live.isEmpty)
        c.bluetoothAvailable(true)
        XCTAssertEqual(attempts.count, 2)
        XCTAssertEqual(events.filter { $0 == "bt_unavailable" }.count, 1)
    }

    func testStartWithBluetoothOffWaitsForIt() {
        let c = make()
        c.start()
        XCTAssertEqual(c.state, .waitingForBluetooth)
        XCTAssertEqual(attempts, [])
        c.bluetoothAvailable(true)
        XCTAssertEqual(attempts.count, 1)
    }

    func testStaleCallbacksCannotReplaceOrTearDownANewerLink() {
        let (c, old) = connectedController()
        XCTAssertTrue(c.disconnected(generation: old, reason: "disconnected"))
        clock.fireNext()
        let current = attempts.last!
        XCTAssertNotEqual(old, current)
        XCTAssertFalse(c.connected(generation: old), "a late 'ready' of the old link")
        XCTAssertTrue(c.connected(generation: current))
        XCTAssertFalse(c.disconnected(generation: old, reason: "late"), "a late disconnect of the old link")
        XCTAssertEqual(c.state, .connected(generation: current))
    }

    func testAHangingAttemptTimesOutAbortsAndRetries() {
        let c = make(timeout: 20)
        c.bluetoothAvailable(true)
        c.start()
        let g = attempts.last!
        XCTAssertEqual(clock.live.last?.delay, 20)
        clock.fireNext()
        XCTAssertEqual(aborts, [g])
        XCTAssertEqual(c.state, .backoff(failures: 1))
        XCTAssertFalse(c.failed(generation: g, reason: "late failure"), "the aborted attempt is stale")
    }

    func testReconnectAfterFailuresIsReportedAsSucceeded() {
        let c = make()
        c.bluetoothAvailable(true)
        c.start()
        XCTAssertTrue(c.failed(generation: attempts.last!, reason: "connect_failed"))
        clock.fireNext()
        XCTAssertTrue(c.connected(generation: attempts.last!))
        XCTAssertEqual(events.last, "reconnect_succeeded")
    }

    // MARK: - Mac sleep / wake

    func testNoRetryWhileAsleepEvenWhenDarkWakesToggleBluetooth() {
        let (c, g) = connectedController()
        XCTAssertTrue(c.disconnected(generation: g, reason: "disconnected")) // a retry is pending
        XCTAssertFalse(c.systemWillSleep(), "in backoff: nothing active for the runner to cancel")
        XCTAssertEqual(c.state, .suspended)
        XCTAssertTrue(clock.live.isEmpty, "the pending retry is cancelled")
        for _ in 0..<50 { c.bluetoothAvailable(false); c.bluetoothAvailable(true) } // dark wakes
        XCTAssertEqual(c.state, .suspended)
        XCTAssertEqual(attempts.count, 1)
        XCTAssertTrue(clock.live.isEmpty)
        XCTAssertEqual(events.filter { $0 == "bt_available" || $0 == "reconnect_attempt" }.count, 1) // the initial attempt only
    }

    func testWakeResumesWithExactlyOneAttemptAndTheBackoffContinues() {
        let (c, g) = connectedController()
        XCTAssertTrue(c.systemWillSleep(), "a connected link: the runner cancels it")
        c.systemDidWake()
        c.systemDidWake() // repeated wake: no second attempt
        XCTAssertEqual(attempts.count, 2)
        XCTAssertEqual(clock.live.count, 1, "only the new attempt's timeout")
        let woke = attempts.last!
        XCTAssertNotEqual(woke, g)
        XCTAssertEqual(c.state, .connecting(generation: woke))
        XCTAssertTrue(c.failed(generation: woke, reason: "connect_failed"))
        XCTAssertEqual(clock.live.last?.delay, reconnectDelay(attempt: 0)) // the existing backoff, no new policy
        XCTAssertEqual(Array(events.suffix(3)), ["wake_resumed", "reconnect_attempt", "reconnect_scheduled"])
    }

    func testWakeWithBluetoothOffWaitsForTheRadio() {
        let (c, _) = connectedController()
        c.systemWillSleep()
        c.bluetoothAvailable(false)
        c.systemDidWake()
        XCTAssertEqual(c.state, .waitingForBluetooth)
        XCTAssertEqual(attempts.count, 1)
        c.bluetoothAvailable(true)
        XCTAssertEqual(attempts.count, 2)
    }

    func testLateCallbacksOfTheAttemptBeforeSleepNeverTouchTheNewState() {
        let c = make()
        c.bluetoothAvailable(true)
        c.start()
        let before = attempts.last!
        let timeoutTimer = clock.live.last!.id
        XCTAssertTrue(c.systemWillSleep(), "a running attempt: the runner stops its scan")
        XCTAssertFalse(c.connected(generation: before))
        XCTAssertFalse(c.failed(generation: before, reason: "connect_failed"))
        XCTAssertFalse(c.disconnected(generation: before, reason: "disconnected"))
        clock.fireRaw(timeoutTimer) // a late attempt timeout
        XCTAssertEqual(c.state, .suspended)
        XCTAssertTrue(aborts.isEmpty)
        c.systemDidWake()
        let after = attempts.last!
        XCTAssertFalse(c.connected(generation: before), "still stale after wake")
        XCTAssertEqual(c.state, .connecting(generation: after))
        XCTAssertTrue(c.connected(generation: after))
    }

    func testStopWhileAsleepIsFinal() {
        let (c, _) = connectedController()
        c.systemWillSleep()
        c.stop()
        c.systemDidWake()
        c.bluetoothAvailable(false); c.bluetoothAvailable(true)
        XCTAssertEqual(c.state, .stopped)
        XCTAssertEqual(attempts.count, 1)
        XCTAssertTrue(clock.live.isEmpty)
    }

    func testStartWhileAsleepWaitsForWake() {
        let c = make()
        c.bluetoothAvailable(true)
        c.systemWillSleep()
        c.start()
        XCTAssertEqual(c.state, .suspended)
        XCTAssertTrue(attempts.isEmpty)
        c.systemDidWake()
        XCTAssertEqual(attempts.count, 1)
    }
}
#endif
