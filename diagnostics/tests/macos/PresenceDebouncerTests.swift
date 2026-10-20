import XCTest
@testable import BridgeyMac

/// Discovery flapping is merged before it reaches the persistent log (diagnostics only).
final class PresenceDebouncerTests: XCTestCase {
    private let a = "25b15cab"
    private let b = "fdc4c4d5"

    private func found(_ peer: String) -> PresenceChange {
        PresenceChange(peer: peer, event: "peer_found", endpointKinds: "hostname", endpointCount: 1, endpointsHash: "114589c5")
    }
    private func lost(_ peer: String) -> PresenceChange {
        PresenceChange(peer: peer, event: "peer_lost", endpointKinds: "none", endpointCount: 0)
    }

    func testAFlappingPeerIsRecordedOnceThenAsOneSummaryWithCountSpanAndFinalState() {
        let d = PresenceDebouncer(quietMs: 30_000, maxWindowMs: 300_000)
        XCTAssertEqual(d.offer([lost(a)], nowMs: 0), [.change(lost(a), delayedMs: 0)]) // first change: at once
        var written: [PresenceRecord] = []
        // The measured pattern: found / lost every ~4 s for one minute, ending found.
        for i in 1...15 { written += d.offer([i % 2 == 1 ? found(a) : lost(a)], nowMs: Int64(i) * 4_000) }
        XCTAssertEqual(written, [], "nothing is written while the peer flaps")
        XCTAssertEqual(d.nextFlushDelayMs(nowMs: 60_000), 30_000)
        XCTAssertEqual(d.flushDue(nowMs: 89_999), [])
        XCTAssertEqual(d.flushDue(nowMs: 90_000), [.flapping(PresenceFlapSummary(
            peer: a, changes: 15, found: 8, lost: 7, endpointsChanged: 0, spanMs: 56_000, final: found(a)))])
        XCTAssertNil(d.nextFlushDelayMs(nowMs: 90_000))
    }

    func testContinuousFlappingWritesASummaryAtMostOncePerWindow() {
        let d = PresenceDebouncer(quietMs: 30_000, maxWindowMs: 300_000)
        var written = d.offer([lost(a)], nowMs: 0)
        for i in 1...300 { // 20 minutes of a change every 4 s
            let t = Int64(i) * 4_000
            written += d.flushDue(nowMs: t) + d.offer([i % 2 == 1 ? found(a) : lost(a)], nowMs: t)
        }
        let summaries = written.compactMap { if case let .flapping(s) = $0 { return s } else { return nil } }
        XCTAssertEqual(written.count, 1 + summaries.count)
        XCTAssertEqual(summaries.count, 3, "~1 entry per 5 minutes instead of 15 per minute")
        let counted = summaries.map(\.changes).reduce(0, +) + d.flushAll(nowMs: 1_200_000).compactMap {
            if case let .flapping(s) = $0 { return s.changes } else { return nil }
        }.reduce(0, +)
        XCTAssertEqual(counted, 300, "every change is counted, none silently dropped")
    }

    func testPeersAreDebouncedIndependently() {
        let d = PresenceDebouncer(quietMs: 30_000, maxWindowMs: 300_000)
        XCTAssertEqual(d.offer([lost(a), lost(b)], nowMs: 0), [.change(lost(a), delayedMs: 0), .change(lost(b), delayedMs: 0)])
        XCTAssertEqual(d.offer([found(a)], nowMs: 4_000), []) // a flaps
        XCTAssertEqual(d.offer([found(a)], nowMs: 8_000), [])
        XCTAssertEqual(d.offer([found(b)], nowMs: 40_000), [ // b was quiet: at once; a is due and written first
            .flapping(PresenceFlapSummary(peer: a, changes: 2, found: 2, lost: 0, endpointsChanged: 0, spanMs: 4_000, final: found(a))),
            .change(found(b), delayedMs: 0),
        ])
    }

    func testAStableChangeAfterAQuietPeriodIsRecordedAtOnce() {
        let d = PresenceDebouncer(quietMs: 30_000, maxWindowMs: 300_000)
        _ = d.offer([found(a)], nowMs: 0)
        XCTAssertEqual(d.offer([lost(a)], nowMs: 30_000), [.change(lost(a), delayedMs: 0)])
        XCTAssertEqual(d.offer([found(a)], nowMs: 600_000), [.change(found(a), delayedMs: 0)])
    }

    func testARealChangeSoonAfterAnotherIsNotLostOnlyDelayed() {
        let d = PresenceDebouncer(quietMs: 30_000, maxWindowMs: 300_000)
        _ = d.offer([lost(a)], nowMs: 0)
        XCTAssertEqual(d.offer([found(a)], nowMs: 5_000), []) // the peer really came back 5 s later
        XCTAssertEqual(d.flushDue(nowMs: 35_000), [.change(found(a), delayedMs: 30_000)], "written as itself, with its delay")
        // A late timer: a due entry is written before a new change, never merged into it.
        _ = d.offer([lost(a)], nowMs: 20_000)
        XCTAssertEqual(d.offer([found(a)], nowMs: 200_000), [.change(lost(a), delayedMs: 180_000), .change(found(a), delayedMs: 0)])
    }

    func testFlushAllWritesEverythingHeld() {
        let d = PresenceDebouncer(quietMs: 30_000, maxWindowMs: 300_000)
        _ = d.offer([lost(a)], nowMs: 0)
        _ = d.offer([found(a)], nowMs: 1_000)
        XCTAssertEqual(d.flushAll(nowMs: 2_000), [.change(found(a), delayedMs: 1_000)])
        XCTAssertEqual(d.flushAll(nowMs: 3_000), [])
    }
}
