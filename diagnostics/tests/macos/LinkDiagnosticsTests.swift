import Network
import XCTest
@testable import BridgeyMac

final class LinkDiagnosticsTests: XCTestCase {
    private final class MemoryStore: OutageStore {
        var values: [String: Data]
        init(_ values: [String: Data] = [:]) { self.values = values }
        func all() -> [String: Data] { values }
        func save(_ deviceID: String, _ summary: Data) { values[deviceID] = summary }
        func remove(_ deviceID: String) { values.removeValue(forKey: deviceID) }
    }

    private var clock: Int64 = 1_000
    private func tracker(_ store: OutageStore = MemoryStore()) -> LinkOutageTracker {
        LinkOutageTracker(store: store) { [unowned self] in self.clock }
    }
    private let phone = "25b15cab-416b-4bb5-add9-c1be5c7e085f"

    // Classification

    func testConnectFailuresAreClassifiedFromThePOSIXError() {
        XCTAssertEqual(classifyConnectFailure(.posix(.ECONNREFUSED)), .connectionRefused)
        XCTAssertEqual(classifyConnectFailure(.posix(.EHOSTUNREACH)), .hostUnreachable)
        XCTAssertEqual(classifyConnectFailure(.posix(.EHOSTDOWN)), .hostUnreachable)
        XCTAssertEqual(classifyConnectFailure(.posix(.ENETUNREACH)), .networkUnreachable)
        XCTAssertEqual(classifyConnectFailure(.posix(.ETIMEDOUT)), .connectTimeout)
        XCTAssertEqual(classifyConnectFailure(.posix(.EACCES)), .unknown)
        XCTAssertEqual(classifyConnectFailure(.dns(-65554)), .unknown)
        XCTAssertEqual(classifyConnectFailure(nil), .unknown)
    }

    func testTransportEndsAreClassifiedWithoutGuessing() {
        XCTAssertEqual(classifyTransportEnd(nil), .peerClosed)
        XCTAssertEqual(classifyTransportEnd(.posix(.ECONNRESET)), .readWriteError)
        XCTAssertEqual(classifyTransportEnd(.posix(.ENETDOWN)), .networkLost)
        XCTAssertEqual(classifyTransportEnd(.dns(-65554)), .unknown)
    }

    // Outage lifecycle

    func testALostSessionStartsOneOutage() {
        let tracker = tracker()
        XCTAssertEqual(tracker.disconnected(phone, reason: .heartbeat), [.outageStarted(deviceID: phone, reason: .heartbeat)])
        XCTAssertEqual(tracker.disconnected(phone, reason: .peerClosed), [])
        XCTAssertEqual(tracker.links[phone]?.open?.reason, .heartbeat)
        XCTAssertEqual(tracker.links[phone]?.lastDisconnect?.reason, .peerClosed)
    }

    func testRepeatedFailuresInOneOutageAreCountedButReportedSparingly() {
        let tracker = tracker()
        _ = tracker.disconnected(phone, reason: .networkLost)
        let reported = (1...20).flatMap { _ in tracker.connectFailed(phone, result: .hostUnreachable) }
        let attempts = reported.compactMap { event -> Int? in
            if case let .connectFailed(_, _, attempts) = event { return attempts }
            return nil
        }
        XCTAssertEqual(attempts, [1, 10, 20])
        XCTAssertEqual(tracker.links[phone]?.open?.attempts, 20)
        XCTAssertEqual(tracker.connectFailed(phone, result: .connectTimeout), [.connectFailed(deviceID: phone, result: .connectTimeout, attempts: 21)])
    }

    func testAFailedConnectWithoutAnOpenOutageStartsOne() {
        XCTAssertEqual(tracker().connectFailed(phone, result: .connectionRefused), [
            .outageStarted(deviceID: phone, reason: .connectionRefused),
            .connectFailed(deviceID: phone, result: .connectionRefused, attempts: 1),
        ])
    }

    func testRecoveryClosesTheOutageWithItsDurationAndAttempts() throws {
        let store = MemoryStore()
        let tracker = tracker(store)
        _ = tracker.disconnected(phone, reason: .heartbeat)
        clock += 500
        _ = tracker.connectFailed(phone, result: .hostUnreachable)
        _ = tracker.connectFailed(phone, result: .hostUnreachable)
        clock += 4_000
        XCTAssertEqual(tracker.connected(phone), [.recovered(deviceID: phone, durationMs: 4_500, attempts: 2)])
        XCTAssertNil(tracker.links[phone]?.open)
        XCTAssertEqual(tracker.lastOutages[phone]?.resolution, .recovered)
        XCTAssertEqual(tracker.lastOutages[phone]?.durationMs, 4_500)
        let stored = try JSONDecoder().decode(OutageSummary.self, from: try XCTUnwrap(store.values[phone]))
        XCTAssertEqual(stored.resolution, .recovered)
        XCTAssertEqual(tracker.connected(phone), [])
    }

    func testANewOutageAfterRecoveryIsSeparate() {
        let tracker = tracker()
        _ = tracker.disconnected(phone, reason: .heartbeat)
        _ = tracker.connected(phone)
        clock += 10_000
        XCTAssertEqual(tracker.disconnected(phone, reason: .peerClosed), [.outageStarted(deviceID: phone, reason: .peerClosed)])
        XCTAssertEqual(tracker.links[phone]?.open?.attempts, 0)
        XCTAssertEqual(tracker.links[phone]?.open?.startedAtMs, 11_000)
    }

    // Persistence across a restart

    func testAnOutageOpenWhenTheProcessEndedIsReportedAsAppRestarted() {
        let store = MemoryStore()
        let first = tracker(store)
        _ = first.disconnected(phone, reason: .heartbeat)
        _ = first.connectFailed(phone, result: .hostUnreachable)
        let restarted = tracker(store)
        let summary = restarted.lastOutages[phone]
        XCTAssertEqual(summary?.resolution, .appRestarted)
        XCTAssertEqual(summary?.reason, .heartbeat)
        XCTAssertEqual(summary?.lastResult, .hostUnreachable)
        XCTAssertNil(summary?.durationMs)
        XCTAssertNil(restarted.links[phone])
        XCTAssertEqual(restarted.connected(phone), [])
        XCTAssertEqual(restarted.lastOutages[phone]?.resolution, .appRestarted)
    }

    func testAFailureAfterARestartContinuesTheRestoredOutageInsteadOfHidingIt() {
        let store = MemoryStore()
        let first = tracker(store)
        _ = first.disconnected(phone, reason: .heartbeat)
        for _ in 0..<3 { _ = first.connectFailed(phone, result: .hostUnreachable) }
        clock += 60_000
        let restarted = tracker(store)
        _ = restarted.connectFailed(phone, result: .hostUnreachable)
        let open = restarted.links[phone]?.open
        XCTAssertEqual(open?.startedAtMs, 1_000)
        XCTAssertEqual(open?.reason, .heartbeat)
        XCTAssertEqual(open?.attempts, 4)
        XCTAssertEqual(open?.restartedDuringOutage, true)
        clock += 1_000
        _ = restarted.connected(phone)
        XCTAssertEqual(restarted.lastOutages[phone]?.resolution, .recovered)
        XCTAssertEqual(restarted.lastOutages[phone]?.restartedDuringOutage, true)
    }

    func testTheStoredAttemptCountIsAlwaysCurrent() throws {
        let store = MemoryStore()
        let tracker = tracker(store)
        for _ in 0..<7 { _ = tracker.connectFailed(phone, result: .hostUnreachable) }
        let stored = try JSONDecoder().decode(OutageSummary.self, from: try XCTUnwrap(store.values[phone]))
        XCTAssertEqual(stored.attempts, 7)
    }

    func testForgettingADeviceRemovesItsDiagnostics() {
        let store = MemoryStore()
        let tracker = tracker(store)
        _ = tracker.disconnected(phone, reason: .heartbeat)
        tracker.forget(phone)
        XCTAssertTrue(tracker.links.isEmpty)
        XCTAssertTrue(tracker.lastOutages.isEmpty)
        XCTAssertTrue(store.values.isEmpty)
    }

    func testAnUnknownStoredReasonReadsAsUnknown() throws {
        let data = Data(#"{"startedAtMs":1,"reason":"future_reason","attempts":2,"resolution":"recovered","endedAtMs":5}"#.utf8)
        let summary = try JSONDecoder().decode(OutageSummary.self, from: data)
        XCTAssertEqual(summary.reason, .unknown)
    }

    func testARecoveredOutageStaysRecoveredAfterARestart() {
        let store = MemoryStore()
        let first = tracker(store)
        _ = first.disconnected(phone, reason: .networkLost)
        _ = first.connected(phone)
        XCTAssertEqual(tracker(store).lastOutages[phone]?.resolution, .recovered)
    }

    func testUnreadableStoredSummariesAreIgnored() {
        XCTAssertTrue(tracker(MemoryStore([phone: Data("not json".utf8)])).lastOutages.isEmpty)
    }

    func testUserDefaultsStoreRoundTripsOnlyItsOwnKeys() throws {
        let suite = "bridgey.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("unrelated", forKey: "settings.something")
        let store = UserDefaultsOutageStore(defaults: defaults)
        store.save(phone, Data("{}".utf8))
        XCTAssertEqual(Array(store.all().keys), [phone])
    }

    // Export

    func testExportCarriesPeerStateWithoutFullIdsOrAddresses() throws {
        let tracker = tracker()
        _ = tracker.disconnected(phone, reason: .heartbeat)
        _ = tracker.connectFailed(phone, result: .hostUnreachable)
        let report = PeerLinkReport(
            deviceID: phone, state: "offline", lastReceivedAgeMs: nil, reconnectAttempts: 3,
            link: tracker.links[phone], lastOutage: tracker.lastOutages[phone]
        ).json()
        XCTAssertEqual(report["peer"] as? String, "25b15cab")
        XCTAssertEqual((report["lastDisconnect"] as? [String: Any])?["reason"] as? String, "heartbeat")
        XCTAssertEqual((report["lastConnect"] as? [String: Any])?["result"] as? String, "host_unreachable")
        XCTAssertEqual((report["openOutage"] as? [String: Any])?["resolution"] as? String, "open")
        XCTAssertNil(report["lastReceivedAgeMs"])
        let text = String(decoding: try JSONSerialization.data(withJSONObject: report), as: UTF8.self)
        XCTAssertFalse(text.contains(phone))
    }

    func testReportCarriesSchema2PeersAndStructuredEvents() throws {
        let diagnostics = BridgeyDiagnostics()
        diagnostics.record(.recovered(deviceID: phone, durationMs: 4_500, attempts: 2))
        diagnostics.record(category: "pairing", event: "connected")
        let data = try diagnostics.report(
            connectionState: "connected", transfers: [], localFeatures: [:], remoteFeatures: [:],
            peers: [PeerLinkReport(deviceID: phone, state: "connected", lastReceivedAgeMs: 1_200, reconnectAttempts: 0, link: nil, lastOutage: nil)]
        )
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["schemaVersion"] as? Int, 3) // schema 3 only adds fields (persistent log, correlation)
        XCTAssertEqual((json["peers"] as? [[String: Any]])?.first?["peer"] as? String, "25b15cab")
        let events = try XCTUnwrap(json["events"] as? [[String: Any]])
        XCTAssertEqual(events[0]["peer"] as? String, "25b15cab")
        XCTAssertEqual(events[0]["durationMs"] as? Int, 4_500)
        XCTAssertEqual(events[0]["attempts"] as? Int, 2)
        XCTAssertNil(events[1]["peer"])
    }
}
