import XCTest
@testable import BridgeyMac

/// Per-attempt events of an unreachable peer are summarised before they reach the log (diagnostics only).
final class AttemptNoiseFilterTests: XCTestCase {
    private let mac = "fdc4c4d5"
    private let phone = "25b15cab"
    /// One failed dial cycle as the Mac records it (measured overnight).
    private let cycle = [("connect", "attempt_started"), ("connect", "timeout"), ("session", "ended_before_auth"),
                         ("attempt", "finished"), ("reconnect", "scheduled"), ("reconnect", "skipped")]

    private func run(_ filter: AttemptNoiseFilter, peer: String, cycles: Int, from start: Int64, every: Int64) -> (written: Int, summaries: [AttemptNoiseFilter.Summary]) {
        var written = 0
        var summaries: [AttemptNoiseFilter.Summary] = []
        for i in 0..<cycles {
            for (category, event) in cycle {
                let result = filter.offer(category: category, event: event, peer: peer, nowMs: start + Int64(i) * every)
                if result.write { written += 1 }
                summaries += result.summaries
            }
        }
        return (written, summaries)
    }

    func testTheFirstAttemptsAreWrittenInFullThenOnlyCountedAndSummarised() {
        let filter = AttemptNoiseFilter(detailedAttempts: 3, summaryEveryMs: 600_000)
        let night = run(filter, peer: mac, cycles: 280, from: 0, every: 100_000) // ~8 hours, a dial every 100 s
        XCTAssertEqual(night.written, 3 * cycle.count, "only the first 3 cycles in full")
        XCTAssertEqual(night.summaries.count, 46, "one summary per 10 minutes instead of ~1,700 events")
        XCTAssertTrue(night.summaries.allSatisfy { $0.reason == "periodic" && $0.peer == mac })
        let reconnected = filter.offer(category: "session", event: "authenticated", peer: mac, nowMs: 28_000_000)
        XCTAssertTrue(reconnected.write)
        XCTAssertEqual(reconnected.summaries.map(\.reason), ["connected"])
        let counted = (night.summaries + reconnected.summaries).map(\.suppressed).reduce(0, +)
        XCTAssertEqual(counted, (280 - 3) * cycle.count, "every suppressed event is counted")
        XCTAssertEqual((night.summaries + reconnected.summaries).map(\.attempts).reduce(0, +), 277)
        XCTAssertEqual(reconnected.summaries.first?.counts.count, 6)
    }

    func testAfterASuccessTheNextOutageIsDetailedAgain() {
        let filter = AttemptNoiseFilter(detailedAttempts: 3, summaryEveryMs: 600_000)
        _ = run(filter, peer: mac, cycles: 10, from: 0, every: 1_000)
        _ = filter.offer(category: "link", event: "recovered", peer: mac, nowMs: 20_000)
        XCTAssertEqual(run(filter, peer: mac, cycles: 3, from: 30_000, every: 1_000).written, 3 * cycle.count)
    }

    func testOutagesSessionsAndPeerlessEventsAreAlwaysWrittenAndPeersAreIndependent() {
        let filter = AttemptNoiseFilter(detailedAttempts: 3, summaryEveryMs: 600_000)
        _ = run(filter, peer: mac, cycles: 20, from: 0, every: 1_000)
        for (category, event) in [("session", "lost"), ("link", "outage_started"), ("heartbeat", "timeout"), ("discovery", "peer_found")] {
            XCTAssertTrue(filter.offer(category: category, event: event, peer: mac, nowMs: 30_000).write, event)
        }
        XCTAssertTrue(filter.offer(category: "connect", event: "timeout", peer: nil, nowMs: 30_000).write)
        XCTAssertEqual(run(filter, peer: phone, cycles: 3, from: 30_000, every: 1_000).written, 3 * cycle.count, "the phone is not affected by the Mac's outage")
    }

    func testStopWritesWhatWasSuppressed() {
        let filter = AttemptNoiseFilter(detailedAttempts: 3, summaryEveryMs: 600_000)
        _ = run(filter, peer: mac, cycles: 5, from: 0, every: 1_000)
        let summaries = filter.flushAll(nowMs: 10_000)
        XCTAssertEqual(summaries.map(\.reason), ["stopped"])
        XCTAssertEqual(summaries.first?.suppressed, 2 * cycle.count)
        XCTAssertEqual(summaries.first?.attempts, 2)
        XCTAssertTrue(filter.flushAll(nowMs: 11_000).isEmpty)
    }

    func testTheDiagnosticsRecorderAppliesTheFilter() {
        let diagnostics = BridgeyDiagnostics(limit: 500, mono: { 0 })
        for _ in 0..<10 { for (category, event) in cycle { diagnostics.record(category: category, event: event, peer: mac) } }
        XCTAssertEqual(diagnostics.snapshot().count, 3 * cycle.count)
        diagnostics.record(category: "session", event: "authenticated", peer: mac)
        XCTAssertEqual(diagnostics.snapshot().suffix(2).map(\.event), ["attempts_suppressed", "authenticated"])
    }
}
