import XCTest
@testable import BridgeyMac

final class DiagnosticLogTests: XCTestCase {
    private final class MemoryShadowStore: ShadowStore {
        var values: [String: Data] = [:]
        func all() -> [String: Data] { values }
        func save(_ key: String, _ value: Data) throws { values[key] = value }
        func remove(_ key: String) throws { values[key] = nil }
    }

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("bridgey-diag-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var directory: URL { root.appendingPathComponent("Diagnostics") }

    private func history(_ log: DiagnosticLog) -> [[String: Any]] {
        XCTAssertTrue(log.flush())
        return log.read().events
    }

    private func files() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    }

    func testEventsArePersistedAndSurviveARestart() {
        let firstLog = DiagnosticLog(directory: directory)
        let first = BridgeyDiagnostics(log: firstLog, runID: "run00001")
        first.recordStart(appVersion: "1.0", platformVersion: "test")
        first.record(category: "session", event: "lost", outcome: "heartbeat", peer: "25b15cab-aaaa", session: "0a1b2c3d")
        first.recordStop()

        let restartedLog = DiagnosticLog(directory: directory)
        let second = BridgeyDiagnostics(log: restartedLog, runID: "run00002")
        second.recordStart(appVersion: "1.0", platformVersion: "test")
        let events = history(restartedLog)

        XCTAssertEqual(events.map { $0["run"] as? String }, ["run00001", "run00001", "run00001", "run00002"])
        XCTAssertEqual(events[1]["ev"] as? String, "lost")
        XCTAssertEqual(events[1]["peer"] as? String, "25b15cab")
        let started = events[3]["data"] as? [String: Any]
        XCTAssertEqual(started?["previousRun"] as? String, "run00001")
        XCTAssertEqual(started?["previousRunEnd"] as? String, "stopped")
        XCTAssertGreaterThan(started?["previousRunLastEventAtMs"] as? Int64 ?? (started?["previousRunLastEventAtMs"] as? Int).map(Int64.init) ?? 0, 1_700_000_000_000)
    }

    func testARunWithoutStopIsReportedAsSuch() {
        let firstLog = DiagnosticLog(directory: directory)
        BridgeyDiagnostics(log: firstLog, runID: "run00001").record(category: "session", event: "authenticated")
        XCTAssertTrue(firstLog.flush())
        let log = DiagnosticLog(directory: directory)
        BridgeyDiagnostics(log: log).recordStart(appVersion: "1.0", platformVersion: "test")
        XCTAssertEqual((history(log).last?["data"] as? [String: Any])?["previousRunEnd"] as? String, "ended_without_stop")
    }

    func testRotationKeepsTheTotalSizeBounded() throws {
        let config = DiagnosticLogConfig(eventFileBytes: 2_000, eventFiles: 3, incidentFileBytes: 1_000, incidentFiles: 2)
        let log = DiagnosticLog(directory: directory, config: config)
        let diagnostics = BridgeyDiagnostics(log: log)
        for index in 0..<500 { diagnostics.record(category: "session", event: "lost", outcome: "heartbeat", peer: "peer\(index)", attempts: index) }
        XCTAssertTrue(log.flush())

        XCTAssertEqual(Set(files().map(\.lastPathComponent)),
                       ["events.jsonl", "events.1.jsonl", "events.2.jsonl", "incidents.jsonl", "incidents.1.jsonl"])
        let sizes = try files().map { try FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? Int ?? 0 }
        XCTAssertLessThanOrEqual(sizes.reduce(0, +), config.totalBytes)
        let attempts = log.read().events.compactMap { $0["attempts"] as? Int }
        XCTAssertEqual(attempts.last, 499)
        XCTAssertEqual(attempts, attempts.sorted())
        XCTAssertEqual(log.status()["olderEventsMayBeDiscarded"] as? Bool, true)
    }

    func testAFailedRotationNeverDeletesMoreHistory() throws {
        let config = DiagnosticLogConfig(eventFileBytes: 1_000, eventFiles: 3, incidentFileBytes: 100_000, incidentFiles: 2)
        let log = DiagnosticLog(directory: directory, config: config)
        let diagnostics = BridgeyDiagnostics(log: log)
        for index in 0..<20 { diagnostics.record(category: "transfer", event: "send_started", attempts: index) }
        XCTAssertTrue(log.flush())
        let eventFiles = { Set(self.files().map(\.lastPathComponent).filter { $0.hasPrefix("events") }) }
        let before = eventFiles()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path) // renames now fail
        for _ in 0..<20 { diagnostics.record(category: "transfer", event: "send_started") }
        XCTAssertTrue(log.flush())
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        for _ in 0..<20 { diagnostics.record(category: "transfer", event: "send_started") } // latched: no further rotation
        XCTAssertTrue(log.flush())
        XCTAssertEqual(eventFiles(), before) // the store_error line may create incidents.jsonl later
        XCTAssertEqual(log.status()["rotationFailed"] as? Bool, true)
        XCTAssertGreaterThan(log.status()["writeErrorsThisRun"] as? Int64 ?? 0, 0)
    }

    func testIncidentsOutliveTheBusierEventChannel() {
        let config = DiagnosticLogConfig(eventFileBytes: 1_500, eventFiles: 2, incidentFileBytes: 5_000, incidentFiles: 2)
        let log = DiagnosticLog(directory: directory, config: config)
        let diagnostics = BridgeyDiagnostics(log: log)
        diagnostics.record(category: "link", event: "outage_started", outcome: "host_unreachable", peer: "fdc4c4d5")
        for _ in 0..<200 { diagnostics.record(category: "transfer", event: "send_started") }
        XCTAssertTrue(log.flush())
        let read = log.read()
        XCTAssertFalse(read.events.contains { $0["ev"] as? String == "outage_started" })
        XCTAssertTrue(read.incidents.contains { $0["ev"] as? String == "outage_started" })
        XCTAssertFalse(read.incidents.contains { $0["cat"] as? String == "transfer" })
    }

    func testConcurrentAppendsProduceOnlyWholeLines() {
        let log = DiagnosticLog(directory: directory, config: DiagnosticLogConfig(queueLimit: 10_000))
        DispatchQueue.concurrentPerform(iterations: 8) { thread in
            for index in 0..<250 {
                log.append(["v": 1, "cat": "connect", "ev": "attempt_started", "seq": thread * 1_000 + index], incident: false)
            }
        }
        XCTAssertTrue(log.flush())
        let read = log.read()
        XCTAssertEqual(read.corruptLines, 0)
        XCTAssertEqual(read.events.count, 2_000)
    }

    func testAFullQueueDropsAndCounts() {
        let log = DiagnosticLog(directory: directory, config: DiagnosticLogConfig(queueLimit: 1))
        for index in 0..<200 { log.append(["v": 1, "seq": index], incident: false) }
        XCTAssertTrue(log.flush())
        let status = log.status()
        let written = status["linesWrittenThisRun"] as? Int64 ?? 0
        let dropped = status["droppedThisRun"] as? Int64 ?? 0
        XCTAssertEqual(written + dropped, 200)
        XCTAssertGreaterThan(written, 0)
    }

    func testATornLastLineIsSkippedAndNeverHidesOlderOrNewerLines() throws {
        let log = DiagnosticLog(directory: directory)
        BridgeyDiagnostics(log: log, runID: "run00001").record(category: "session", event: "authenticated")
        XCTAssertTrue(log.flush())
        let handle = try FileHandle(forWritingTo: directory.appendingPathComponent("events.jsonl"))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"v":1,"ts":"2026-10-15T11:"#.utf8)) // a crash mid-write
        try handle.close()

        let restarted = DiagnosticLog(directory: directory)
        XCTAssertEqual(restarted.previousRun?["run"] as? String, "run00001")
        BridgeyDiagnostics(log: restarted, runID: "run00002").record(category: "session", event: "lost", outcome: "heartbeat")
        XCTAssertTrue(restarted.flush())
        let read = restarted.read()
        XCTAssertEqual(read.corruptLines, 1)
        XCTAssertEqual(read.events.map { $0["ev"] as? String }, ["authenticated", "lost"])
    }

    func testADiskErrorIsCountedAndNeverThrown() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("not a directory".utf8).write(to: directory) // the log directory cannot be created
        let log = DiagnosticLog(directory: directory)
        let diagnostics = BridgeyDiagnostics(log: log)
        diagnostics.record(category: "session", event: "lost", outcome: "heartbeat")
        XCTAssertTrue(log.flush())
        // The store_error event is recorded on the main queue.
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertTrue(log.flush())
        XCTAssertGreaterThanOrEqual(log.status()["writeErrorsThisRun"] as? Int64 ?? 0, 1)
        XCTAssertEqual(diagnostics.snapshot().filter { $0.event == "store_error" }.count, 1)
        XCTAssertNotNil(diagnostics.persistentLogJSON()["status"])
    }

    func testExportContainsHistoryIncidentsAndMetadata() throws {
        let log = DiagnosticLog(directory: directory)
        let diagnostics = BridgeyDiagnostics(log: log)
        diagnostics.recordStart(appVersion: "1.0", platformVersion: "test")
        diagnostics.record(category: "heartbeat", event: "timeout", peer: "25b15cab", data: ["sinceLastReceivedMs": Int64(31_400)])
        let data = try diagnostics.report(connectionState: "connected", transfers: [], localFeatures: [:], remoteFeatures: [:])
        let report = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(report["schemaVersion"] as? Int, 3)
        let persistent = try XCTUnwrap(report["persistentLog"] as? [String: Any])
        XCTAssertEqual(persistent["available"] as? Bool, true)
        let history = try XCTUnwrap(persistent["history"] as? [[String: Any]])
        XCTAssertEqual(history.count, 2)
        XCTAssertEqual((history[1]["data"] as? [String: Any])?["sinceLastReceivedMs"] as? Int, 31_400)
        XCTAssertEqual((persistent["incidents"] as? [Any])?.count, 2)
        let status = try XCTUnwrap(persistent["status"] as? [String: Any])
        XCTAssertEqual((status["limits"] as? [String: Any])?["totalBytes"] as? Int, DiagnosticLogConfig().totalBytes)
        XCTAssertEqual(BridgeyDiagnostics().persistentLogJSON()["reason"] as? String, "not_configured")
    }

    func testAttemptsAreCorrelatedAcrossStagesPerPeer() {
        let log = DiagnosticLog(directory: directory)
        let diagnostics = BridgeyDiagnostics(log: log)
        var mono: Int64 = 1_000
        let shadow = RetryShadow(
            store: MemoryShadowStore(), writes: DiagnosticWriteCounter(), diagnosticsTotal: { diagnostics.recordedTotal },
            record: { event, outcome, peer, attempts in
                diagnostics.record(category: "shadow", event: event, outcome: outcome, peer: peer, attempts: attempts, kind: BridgeyDiagnosticEvent.kindPrediction)
            },
            now: { 0 }, jitter: { 0 }, mono: { mono },
            onAttempt: { entry in
                diagnostics.record(category: "attempt", event: entry.event, outcome: entry.result, peer: entry.peer,
                                   durationMs: entry.durationMs, attempt: entry.n, session: entry.session, data: entry.facts)
            }
        )
        let phone = shadow.attemptStarted("phone-aaaa", trigger: .backoff, endpointKind: "hostname")
        let work = shadow.attemptStarted("workmac-b", trigger: .presence, endpointKind: "hostname")
        mono += 5_000
        shadow.attemptFailed("workmac-b", reason: .hostUnreachable, identityMismatch: false, attempt: work)
        shadow.attemptTransport("phone-aaaa", attempt: phone)
        shadow.attemptAuthenticated("phone-aaaa", attempt: phone, session: "0a1b2c3d")
        shadow.active("phone-aaaa", attempt: phone)
        shadow.attemptRoute("phone-aaaa", attempt: phone, route: AttemptRoute(type: "wifi", evidence: "connected_path"))

        let attempts = history(log).filter { $0["cat"] as? String == "attempt" }
        let failed = attempts.first { $0["peer"] as? String == "workmac-" }
        XCTAssertEqual(failed?["attempt"] as? Int, work)
        XCTAssertEqual(failed?["out"] as? String, "failed")
        XCTAssertEqual((failed?["data"] as? [String: Any])?["reason"] as? String, "host_unreachable")
        XCTAssertNil((failed?["data"] as? [String: Any])?["transportMs"]) // a failed TCP connect is not a session failure
        XCTAssertEqual(failed?["durationMs"] as? Int, 5_000)
        let active = attempts.filter { $0["peer"] as? String == "phone-aa" }
        XCTAssertEqual(active.map { $0["ev"] as? String }, ["finished", "route"])
        XCTAssertTrue(active.allSatisfy { $0["attempt"] as? Int == phone && $0["session"] as? String == "0a1b2c3d" })
        XCTAssertEqual((active.last?["data"] as? [String: Any])?["route"] as? String, "wifi")
        XCTAssertNotEqual(phone, work)
    }

    func testPredictionsAreMarkedAndNeverMixedWithObservations() {
        let log = DiagnosticLog(directory: directory)
        let diagnostics = BridgeyDiagnostics(log: log)
        let shadow = RetryShadow(
            store: MemoryShadowStore(), writes: DiagnosticWriteCounter(), diagnosticsTotal: { diagnostics.recordedTotal },
            record: { event, outcome, peer, attempts in
                diagnostics.record(category: "shadow", event: event, outcome: outcome, peer: peer, attempts: attempts, kind: BridgeyDiagnosticEvent.kindPrediction)
            },
            now: { 0 }, jitter: { 0 }, mono: { 0 },
            onAttempt: { entry in
                diagnostics.record(category: "attempt", event: entry.event, outcome: entry.result, peer: entry.peer, attempt: entry.n, data: entry.facts)
            }
        )
        for _ in 0..<6 {
            let n = shadow.attemptStarted("phone-aaaa", trigger: .backoff)
            shadow.attemptFailed("phone-aaaa", reason: .connectTimeout, identityMismatch: false, attempt: n)
        }
        let events = history(log)
        let predictions = events.filter { $0["kind"] as? String == "prediction" }
        XCTAssertFalse(predictions.isEmpty)
        XCTAssertTrue(predictions.allSatisfy { $0["cat"] as? String == "shadow" })
        let observed = events.filter { $0["cat"] as? String == "attempt" }
        XCTAssertTrue(observed.allSatisfy { $0["kind"] as? String == "observed" })
        XCTAssertTrue(observed.allSatisfy { ($0["data"] as? [String: Any])?["predicted"] == nil })
    }

    func testAddressesHostnamesAndObjectsNeverReachTheLog() throws {
        let log = DiagnosticLog(directory: directory)
        let diagnostics = BridgeyDiagnostics(log: log)
        diagnostics.record(category: "connect", event: "tcp_failed", outcome: "failed to connect to /192.168.0.39 (port 42458)", data: [
            "host": "Android_AYYHWO9Q.local.",
            "v6": "fe80::e475:6dff:fe82:25c6",
            "object": ["private"],
        ])
        XCTAssertTrue(log.flush())
        let raw = try files().map { try String(contentsOf: $0, encoding: .utf8) }.joined()
        for secret in ["192.168", "AYYHWO9Q", "fe80", "e475", "private"] {
            XCTAssertFalse(raw.localizedCaseInsensitiveContains(secret), secret)
        }
        let line = try XCTUnwrap(log.read().events.first)
        XCTAssertEqual(line["out"] as? String, "redacted")
        XCTAssertEqual((line["data"] as? [String: Any])?["host"] as? String, "redacted")
        XCTAssertNil((line["data"] as? [String: Any])?["object"])
        // A clock time is not an address.
        diagnostics.record(category: "app", event: "started", data: ["time": "11:44:53", "v6full": "2a02:8308:6092:1c00:0:0:0:39"])
        XCTAssertTrue(log.flush())
        let second = log.read().events.last?["data"] as? [String: Any]
        XCTAssertEqual(second?["time"] as? String, "11_44_53")
        XCTAssertEqual(second?["v6full"] as? String, "redacted")
    }
}
