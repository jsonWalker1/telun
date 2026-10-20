import XCTest
@testable import BridgeyMac

/// BLE write-path observability: counters, the blocked episode (reported once), and the label that
/// tells the observable situations of a silent link apart. Diagnostics only.
final class BleWriteDiagnosticsTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000)
    private func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    private func classify(_ stats: BleWriteStats, connected: Bool = true, canSend: Bool = true, now: TimeInterval) -> BleWriteDiagnosis {
        BleWriteDiagnosis.classify(stats, peripheralConnected: connected, canSendNow: canSend, maxAppQueue: 128, window: 15, at: at(now))
    }

    func testCountersSeparateTheAppQueueFromWhatWasHandedToCoreBluetooth() {
        var stats = BleWriteStats()
        stats.queued(depth: 3)
        stats.handed(depth: 2, at: at(1))
        stats.handed(depth: 1, at: at(1))
        stats.pumpStopped(depth: 1, coreBluetoothRefused: true, at: at(1))
        XCTAssertEqual(stats.appQueueDepth, 1)
        XCTAssertEqual(stats.maxAppQueueDepth, 3)
        XCTAssertEqual(stats.chunksHandedToCoreBluetooth, 2)
        XCTAssertEqual(stats.blockedEpisodes, 1)
        let snapshot = stats.snapshot(at: at(4))
        XCTAssertEqual(snapshot["blockedForMs"] as? Int, 3_000)
        XCTAssertEqual(snapshot["sinceHandedMs"] as? Int, 3_000)
        XCTAssertNil(snapshot["coreBluetoothPending"] ?? nil, "CoreBluetooth's own queue is not reported: the API does not give it")
    }

    func testABlockedEpisodeIsCountedOnceAndReportedOnce() {
        var stats = BleWriteStats()
        stats.queued(depth: 5)
        stats.pumpStopped(depth: 5, coreBluetoothRefused: true, at: at(0))
        stats.pumpStopped(depth: 5, coreBluetoothRefused: true, at: at(1)) // still the same episode
        XCTAssertFalse(stats.shouldReportBlocked(at: at(1.5)), "not yet 2 s")
        XCTAssertTrue(stats.shouldReportBlocked(at: at(2)))
        XCTAssertFalse(stats.shouldReportBlocked(at: at(10)), "bounded: once per episode")
        stats.ready(at: at(11))
        stats.pumpStopped(depth: 0, coreBluetoothRefused: false, at: at(11)) // drained: episode over
        stats.pumpStopped(depth: 2, coreBluetoothRefused: true, at: at(20))
        XCTAssertEqual(stats.blockedEpisodes, 2)
        XCTAssertTrue(stats.shouldReportBlocked(at: at(23)), "a new episode is reported again")
    }

    func testTheLabelsTellTheObservableSituationsApart() {
        XCTAssertEqual(classify(BleWriteStats(), connected: false, now: 0), .linkGone)

        var blocked = BleWriteStats()
        blocked.queued(depth: 4)
        blocked.handed(depth: 4, at: at(0))
        blocked.pumpStopped(depth: 4, coreBluetoothRefused: true, at: at(1))
        XCTAssertEqual(classify(blocked, canSend: false, now: 5), .coreBluetoothNotAccepting)
        blocked.ready(at: at(3)) // a "ready" came after it blocked: not stuck in CoreBluetooth
        XCTAssertNotEqual(classify(blocked, canSend: false, now: 5), .coreBluetoothNotAccepting)

        var filling = BleWriteStats()
        filling.queued(depth: 70)
        XCTAssertEqual(classify(filling, now: 1), .appQueueFilling)

        var idle = BleWriteStats()
        idle.handed(depth: 0, at: at(0))
        idle.received(at: at(0))
        XCTAssertEqual(classify(idle, now: 30), .appNotWriting, "nothing queued, nothing handed in 15 s")

        var noReply = BleWriteStats()
        noReply.handed(depth: 0, at: at(28))
        noReply.received(at: at(5))
        XCTAssertEqual(classify(noReply, now: 30), .writesFlowNoReply)

        var healthy = BleWriteStats()
        healthy.handed(depth: 0, at: at(28))
        healthy.received(at: at(29))
        XCTAssertEqual(classify(healthy, now: 30), .undetermined, "nothing wrong to single out")
    }
}
