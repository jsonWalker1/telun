import XCTest
@testable import BridgeyMac

/// BLE transport (Phase B1): the Mac's link acquisition (generations, backoff, Bluetooth, sleep/wake,
/// several phones) and the peripheral book. Pure: a manual scheduler, no CoreBluetooth.
final class BleLinkLifecycleTests: XCTestCase {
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
        func fireNext() {
            guard let timer = live.first else { return XCTFail("no live timer") }
            cancelled.insert(timer.id)
            timer.work()
        }
        /// A cancelled timer firing anyway (a late DispatchWorkItem): it must do nothing.
        func fireRaw(_ id: Int) { timers.first { $0.id == id }?.work() }
    }

    private var clock = Clock()
    private var attempts: [Int] = []
    private var aborts: [Int] = []
    private var events: [String] = []
    /// Phones that still need a link.
    private var missing = 1

    private func make() -> BleLinkAcquisition {
        clock = Clock()
        attempts = []; aborts = []; events = []
        let a = BleLinkAcquisition(schedule: clock.schedule)
        a.needsLink = { [unowned self] in self.missing > 0 }
        a.onAttempt = { [unowned self] in self.attempts.append($0) }
        a.onAbort = { [unowned self] in self.aborts.append($0) }
        a.onEvent = { [unowned self] event, _ in self.events.append(event) }
        return a
    }

    private func linked() -> (BleLinkAcquisition, Int) {
        let a = make()
        a.bluetoothAvailable(true)
        a.start()
        let g = attempts.last!
        missing = 0
        XCTAssertTrue(a.attemptSucceeded(generation: g))
        XCTAssertEqual(a.state, .idle)
        return (a, g)
    }

    func testALostLinkIsLookedForAgainWithTheExistingBackoff() {
        let (a, _) = linked()
        missing = 1
        a.linkLost()
        XCTAssertEqual(a.state, .backoff(failures: 1))
        XCTAssertEqual(clock.live.last?.delay, reconnectDelay(attempt: 0))
        clock.fireNext()
        XCTAssertEqual(attempts.count, 2)
        XCTAssertTrue(a.attemptFailed(generation: attempts.last!, reason: "connect_failed"))
        XCTAssertEqual(clock.live.last?.delay, reconnectDelay(attempt: 1), "no second backoff policy")
    }

    func testAServicesChangedCloseIsLookedForAgainWithTheNormalReconnect() {
        // BleCentral closes the link with `gatt_services_changed`, which reports linkLost() like any
        // other close: the same 1 s first retry, no special policy.
        let (a, _) = linked()
        missing = 1
        a.linkLost()
        XCTAssertEqual(a.state, .backoff(failures: 1))
        XCTAssertEqual(clock.live.last?.delay, reconnectDelay(attempt: 0))
        clock.fireNext()
        XCTAssertEqual(attempts.count, 2, "one new attempt")
        missing = 0
        XCTAssertTrue(a.attemptSucceeded(generation: attempts.last!))
        XCTAssertEqual(a.state, .idle)
    }

    func testAServicesChangedDuringSetupFailsOnlyThatAttempt() {
        missing = 1
        let a = make()
        a.bluetoothAvailable(true)
        a.start()
        let g = attempts.last!
        XCTAssertTrue(a.attemptFailed(generation: g, reason: BleServiceChange.reason))
        XCTAssertEqual(clock.live.last?.delay, reconnectDelay(attempt: 0), "the existing retry, unchanged")
        XCTAssertFalse(a.attemptFailed(generation: g, reason: BleServiceChange.reason), "a late second report changes nothing")
    }

    func testSeveralPhonesAreLinkedOneAttemptAtATime() {
        missing = 2
        let a = make()
        a.bluetoothAvailable(true)
        a.start()
        let first = attempts.last!
        missing = 1
        XCTAssertTrue(a.attemptSucceeded(generation: first))
        XCTAssertEqual(attempts.count, 2, "still a phone without a link: the next attempt starts at once")
        XCTAssertEqual(clock.live.count, 1, "only that attempt's timeout")
        missing = 0
        XCTAssertTrue(a.attemptSucceeded(generation: attempts.last!))
        XCTAssertEqual(a.state, .idle)
        XCTAssertTrue(clock.live.isEmpty)
        XCTAssertFalse(a.attemptSucceeded(generation: first), "stale")
    }

    func testAnAttemptThatTimesOutIsAbortedAndRetried() {
        let a = make()
        a.bluetoothAvailable(true)
        a.start()
        let g = attempts.last!
        clock.fireNext() // the 20 s attempt timeout
        XCTAssertEqual(aborts, [g])
        XCTAssertEqual(a.state, .backoff(failures: 1))
        XCTAssertFalse(a.attemptSucceeded(generation: g), "a late success of the aborted attempt is stale")
    }

    func testBluetoothOffWaitsAndOnResumesWithOneAttempt() {
        let a = make()
        a.start()
        XCTAssertEqual(a.state, .waitingForBluetooth)
        XCTAssertTrue(attempts.isEmpty)
        a.bluetoothAvailable(true)
        XCTAssertEqual(attempts.count, 1)
        let g = attempts.last!
        a.bluetoothAvailable(false)
        XCTAssertEqual(a.state, .waitingForBluetooth)
        XCTAssertTrue(clock.live.isEmpty)
        XCTAssertFalse(a.attemptFailed(generation: g, reason: "late"))
        a.bluetoothAvailable(true)
        XCTAssertEqual(attempts.count, 2)
    }

    func testNoAttemptWhileAsleepEvenWhenDarkWakesToggleBluetooth() {
        let (a, _) = linked()
        missing = 1
        a.linkLost() // a retry is pending
        a.systemWillSleep()
        XCTAssertEqual(a.state, .suspended)
        XCTAssertTrue(clock.live.isEmpty, "the pending retry is cancelled")
        for _ in 0..<50 { a.bluetoothAvailable(false); a.bluetoothAvailable(true) }
        a.linkLost()
        a.peersChanged()
        XCTAssertEqual(a.state, .suspended)
        XCTAssertEqual(attempts.count, 1)
        XCTAssertTrue(clock.live.isEmpty)
    }

    func testWakeResumesWithExactlyOneAttemptAndLateCallbacksAreStale() {
        let a = make()
        a.bluetoothAvailable(true)
        a.start()
        let before = attempts.last!
        let timeout = clock.live.last!.id
        XCTAssertTrue(a.systemWillSleep(), "an attempt was running: the central stops its scan")
        XCTAssertFalse(a.attemptSucceeded(generation: before))
        XCTAssertFalse(a.attemptFailed(generation: before, reason: "late"))
        clock.fireRaw(timeout)
        XCTAssertTrue(aborts.isEmpty)
        a.systemDidWake()
        a.systemDidWake()
        XCTAssertEqual(attempts.count, 2)
        XCTAssertEqual(a.state, .attempting(generation: attempts.last!))
        XCTAssertEqual(Array(events.suffix(2)), ["wake_resumed", "reconnect_attempt"])
    }

    func testStopIsFinalAlsoWhileAsleep() {
        let (a, _) = linked()
        a.systemWillSleep()
        a.stop()
        a.systemDidWake()
        a.bluetoothAvailable(true)
        missing = 1
        a.linkLost()
        a.peersChanged()
        XCTAssertEqual(a.state, .stopped)
        XCTAssertEqual(attempts.count, 1)
        XCTAssertTrue(clock.live.isEmpty)
    }

    func testNothingToLinkMeansIdleUntilTrustChanges() {
        missing = 0
        let a = make()
        a.bluetoothAvailable(true)
        a.start()
        XCTAssertEqual(a.state, .idle)
        XCTAssertTrue(attempts.isEmpty, "no trusted phone: no scanning")
        missing = 1
        a.peersChanged()
        XCTAssertEqual(attempts.count, 1)
    }

    func testAnAbsentPhoneIsLookedForSlowlyAfterTenFailuresAndQuicklyAgainAfterWakeOrTrustChange() {
        let a = make()
        a.bluetoothAvailable(true)
        a.start()
        var delays: [TimeInterval] = []
        for _ in 0..<12 {
            XCTAssertTrue(a.attemptFailed(generation: attempts.last!, reason: "attempt_timeout"))
            delays.append(clock.live.last!.delay)
            clock.fireNext()
        }
        XCTAssertEqual(Array(delays.prefix(10)), (0..<10).map { reconnectDelay(attempt: $0) }, "the existing backoff first")
        XCTAssertEqual(Array(delays.suffix(2)), [120, 120], "then every 2 minutes")
        a.systemWillSleep()
        a.systemDidWake()
        XCTAssertTrue(a.attemptFailed(generation: attempts.last!, reason: "attempt_timeout"))
        XCTAssertEqual(clock.live.last?.delay, reconnectDelay(attempt: 9), "after a wake: the normal backoff")
        clock.fireNext()
        XCTAssertTrue(a.attemptFailed(generation: attempts.last!, reason: "attempt_timeout")) // slow again
        XCTAssertEqual(clock.live.last?.delay, 120)
        let before = attempts.count
        a.peersChanged() // a phone was paired: looked for at once
        XCTAssertEqual(attempts.count, before + 1)
    }

    // MARK: - Book

    private final class Handle {}

    func testTheBookKeepsAttemptEstablishedAndStalePeripheralsApart() {
        let book = BleLinkBook<Handle>()
        let a = UUID(), b = UUID(), c = UUID()
        let ha = Handle(), hb = Handle(), hc = Handle()
        book.beginAttempt(generation: 1)
        XCTAssertTrue(book.adopt(id: a, handle: ha, generation: 1))
        XCTAssertFalse(book.adopt(id: b, handle: hb, generation: 1), "one peripheral per attempt")
        book.promote(id: a)
        XCTAssertTrue(book.isEstablished(a))
        book.beginAttempt(generation: 2)
        XCTAssertFalse(book.adopt(id: a, handle: ha, generation: 2), "an established link is never an attempt")
        XCTAssertTrue(book.adopt(id: b, handle: hb, generation: 2))
        XCTAssertEqual(book.connectDecision(id: b), .proceed)
        XCTAssertEqual(book.connectDecision(id: c), .cancelStale)
        XCTAssertTrue(book.systemConnected([(a, ha), (b, hb), (c, hc)]).elementsEqual([hc], by: ===), "only the foreign system connection")
        XCTAssertEqual(book.endAttempt().count, 1) // b, for cancellation
        XCTAssertTrue(book.takeStale().isEmpty, "the established link is not stale")
        XCTAssertEqual(book.forget(id: a), .established)
        XCTAssertEqual(book.forget(id: a), .unknown, "a second disconnect callback changes nothing")
    }

    func testAfterBluetoothLossEverythingRetainedIsCancelledByTheNextCleanup() {
        let book = BleLinkBook<Handle>()
        let a = UUID(), b = UUID()
        book.beginAttempt(generation: 1)
        _ = book.adopt(id: a, handle: Handle(), generation: 1)
        book.promote(id: a)
        book.beginAttempt(generation: 2)
        _ = book.adopt(id: b, handle: Handle(), generation: 2)
        book.abandonAll() // radio off: nothing can be cancelled now
        XCTAssertEqual(book.retainedCount, 2)
        book.beginAttempt(generation: 3)
        XCTAssertEqual(book.takeStale().count, 2, "the old link and the old attempt are cancelled before scanning")
        XCTAssertEqual(book.retainedCount, 0)
    }
}
