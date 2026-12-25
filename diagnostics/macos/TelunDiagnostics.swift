import Foundation

/// A categorical or numeric fact attached to a diagnostic event (never free text or objects).
enum DiagnosticValue: Codable, Equatable {
    case string(String)
    case int(Int64)
    case bool(Bool)

    var json: Any {
        switch self {
        case let .string(value): return value
        case let .int(value): return value
        case let .bool(value): return value
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Int64.self) { self = .int(value) }
        else { self = .string(try container.decode(String.self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(value): try container.encode(value)
        case let .int(value): try container.encode(value)
        case let .bool(value): try container.encode(value)
        }
    }
}

struct TelunDiagnosticEvent: Codable, Equatable {
    let timestamp: String
    let category: String
    let event: String
    let outcome: String
    /// 8-character device id prefix, when the event concerns one peer (schema 2).
    var peer: String? = nil
    var durationMs: Int64? = nil
    var attempts: Int? = nil
    // PERSISTENT DIAGNOSTICS V1 (schema 3): correlation fields.
    /// Monotonic milliseconds (CLOCK_MONOTONIC: includes sleep); only comparable within one run.
    var mono: Int64? = nil
    /// Order of this event within its run.
    var seq: Int64 = 0
    /// Attempt journal number of an outgoing attempt; absent when the event cannot be tied to one.
    var attempt: Int? = nil
    /// 8-hex pseudonym of the session id (equal on both peers); absent when unknown.
    var session: String? = nil
    /// "observed" (it happened) or "prediction" (retry shadow: what a candidate policy would do).
    var kind: String = TelunDiagnosticEvent.kindObserved
    /// Extra categorical / numeric facts.
    var data: [String: DiagnosticValue]? = nil

    static let kindObserved = "observed"
    static let kindPrediction = "prediction"

    /// One persisted JSONL line.
    func line(run: String) -> [String: Any] {
        var line: [String: Any] = [
            "v": 1, "ts": timestamp, "run": run, "seq": seq, "cat": category, "ev": event, "out": outcome, "kind": kind,
        ]
        if let mono { line["mono"] = mono }
        if let peer { line["peer"] = peer }
        if let attempt { line["attempt"] = attempt }
        if let session { line["session"] = session }
        if let durationMs { line["durationMs"] = durationMs }
        if let attempts { line["attempts"] = attempts }
        if let data, !data.isEmpty { line["data"] = data.mapValues(\.json) }
        return line
    }
}

/// Bounded in-memory ring of diagnostic events plus (PERSISTENT DIAGNOSTICS V1) an optional
/// persistent JSONL log. Recording never blocks on the disk and never throws.
final class TelunDiagnostics {
    /// Categories also written to the longer-kept incidents channel.
    static let incidentCategories: Set<String> = ["app", "link", "net", "power", "heartbeat", "session", "diagnostics", "discovery"]
    /// BLE transport: link losses and refusals are incidents; per-attempt progress stays in events.
    static let bleIncidents: Set<String> = ["link_lost", "peer_rejected", "auth_failed", "auth_timeout", "transport_error"]

    private let limit: Int
    private let log: DiagnosticLog?
    private let mono: () -> Int64
    /// Identifies this process run in every persisted line.
    let runID: String
    private var events: [TelunDiagnosticEvent] = []
    private var seq: Int64 = 0
    /// Per-attempt events of a peer that stays unreachable are summarised, not all written.
    private let attemptNoise = AttemptNoiseFilter()
    /// R3a: every event ever recorded by this process (the ring keeps only the last `limit`).
    private(set) var recordedTotal: Int64 = 0
    private let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    init(
        limit: Int = 200,
        log: DiagnosticLog? = nil,
        mono: @escaping () -> Int64 = { Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000) },
        runID: String = TelunDiagnostics.newRunID()
    ) {
        self.limit = limit
        self.log = log
        self.mono = mono
        self.runID = runID
        // A storage failure is itself diagnosable: kept in memory (and on disk if it recovers).
        log?.onFirstError = { [weak self] error in
            DispatchQueue.main.async { self?.record(category: "diagnostics", event: "store_error", outcome: error) }
        }
    }

    static func newRunID() -> String {
        String((0..<8).map { _ in "0123456789abcdef".randomElement()! })
    }

    func record(
        category: String,
        event: String,
        outcome: String = "ok",
        peer: String? = nil,
        durationMs: Int64? = nil,
        attempts: Int? = nil,
        attempt: Int? = nil,
        session: String? = nil,
        kind: String = TelunDiagnosticEvent.kindObserved,
        data: [String: Any?] = [:]
    ) {
        let noise = attemptNoise.offer(category: category, event: event, peer: peer.map { String($0.prefix(8)) }, nowMs: mono())
        noise.summaries.forEach(recordSuppressed)
        guard noise.write else { return }
        seq += 1
        let facts = data.reduce(into: [String: DiagnosticValue]()) { result, item in
            if let value = safeValue(item.value) {
                let key = String(item.key.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") ? $0 : "_" }.prefix(40))
                result[key] = value
            }
        }
        let entry = TelunDiagnosticEvent(
            timestamp: formatter.string(from: Date()),
            category: token(category),
            event: token(event),
            outcome: token(outcome),
            peer: peer.map { token(String($0.prefix(8))) },
            durationMs: durationMs,
            attempts: attempts,
            mono: mono(),
            seq: seq,
            attempt: attempt,
            session: session.map(token),
            kind: token(kind),
            data: facts.isEmpty ? nil : facts
        )
        events.append(entry)
        recordedTotal += 1
        if events.count > limit { events.removeFirst(events.count - limit) }
        // Per-attempt noise stays out of incidents (link/connect_failed summarises failed attempts there).
        let incident = (Self.incidentCategories.contains(entry.category) && !(entry.category == "session" && entry.event == "ended_before_auth"))
            || (entry.category == "reconnect" && (entry.event == "skipped" || entry.event == "stopped"))
            || (entry.category == "ble" && Self.bleIncidents.contains(entry.event))
        log?.append(entry.line(run: runID), incident: incident)
    }

    /// CONNECTIVITY DIAGNOSTICS V1: one entry per outage event (see LinkOutageTracker).
    func record(_ event: LinkEvent) {
        switch event {
        case let .outageStarted(deviceID, reason):
            record(category: "link", event: "outage_started", outcome: reason.token, peer: deviceID)
        case let .connectFailed(deviceID, result, attempts):
            record(category: "link", event: "connect_failed", outcome: result.token, peer: deviceID, attempts: attempts)
        case let .recovered(deviceID, durationMs, attempts):
            record(category: "link", event: "recovered", peer: deviceID, durationMs: durationMs, attempts: attempts)
        }
    }

    /// App start: records this run and how the previous one ended (its last persisted event).
    func recordStart(appVersion: String, platformVersion: String, extra: [String: Any?] = [:]) {
        let previous = log?.previousRun
        let end: String
        if log == nil { end = "unknown" }
        else if let previous {
            end = previous["cat"] as? String == "app" && previous["ev"] as? String == "stopped" ? "stopped" : "ended_without_stop"
        } else { end = "no_history" }
        record(category: "app", event: "started", data: [
            "appVersion": appVersion,
            "platformVersion": platformVersion,
            "previousRun": previous?["run"] as? String,
            "previousRunEnd": end,
            "previousRunLastEventAtMs": (previous?["ts"] as? String).flatMap { formatter.date(from: $0) }
                .map { Int64($0.timeIntervalSince1970 * 1000) },
        ].merging(extra) { current, _ in current })
    }

    /// App termination: the last event of a clean run, written before the process exits (bounded wait).
    private func recordSuppressed(_ summary: AttemptNoiseFilter.Summary) {
        record(category: "diagnostics", event: "attempts_suppressed", outcome: summary.reason, peer: summary.peer,
               durationMs: summary.spanMs, attempts: summary.attempts,
               data: summary.counts.mapValues { $0 as Any? }.merging(["suppressed": summary.suppressed]) { a, _ in a })
    }

    func recordStop() {
        attemptNoise.flushAll(nowMs: mono()).forEach(recordSuppressed)
        record(category: "app", event: "stopped")
        log?.flush(timeout: 1)
    }

    func snapshot() -> [TelunDiagnosticEvent] { events }

    func report(
        connectionState: String,
        transfers: [FileTransferRow],
        localFeatures: [TelunFeature: Bool],
        remoteFeatures: [TelunFeature: Bool],
        peers: [PeerLinkReport] = [],
        retryShadow: [String: Any]? = nil
    ) throws -> Data {
        var payload = try reportPayload(connectionState: connectionState, transfers: transfers, localFeatures: localFeatures,
                                        remoteFeatures: remoteFeatures, peers: peers, retryShadow: retryShadow)
        payload["persistentLog"] = persistentLogJSON()
        return try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
    }

    /// The export without the persistent history (main-thread state only).
    func reportPayload(
        connectionState: String,
        transfers: [FileTransferRow],
        localFeatures: [TelunFeature: Bool],
        remoteFeatures: [TelunFeature: Bool],
        peers: [PeerLinkReport] = [],
        retryShadow: [String: Any]? = nil
    ) throws -> [String: Any] {
        let featureObject: ([TelunFeature: Bool]) -> [String: Bool] = { features in
            Dictionary(uniqueKeysWithValues: TelunFeature.allCases.map { ($0.rawValue, features[$0] != false) })
        }
        var payload: [String: Any] = [
            "schemaVersion": 3,
            "generatedAt": formatter.string(from: Date()),
            "appVersion": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development",
            "platform": "macos",
            "osVersion": ProcessInfo.processInfo.operatingSystemVersionString,
            "runId": runID,
            "connectionState": token(connectionState),
            "activeTransferCount": transfers.filter { $0.active }.count,
            "historyCount": transfers.filter { !$0.active }.count,
            "localFeatures": featureObject(localFeatures),
            "remoteFeatures": featureObject(remoteFeatures),
            "peers": peers.map { $0.json() },
            "events": try events.map { event in
                let data = try JSONEncoder().encode(event)
                return try JSONSerialization.jsonObject(with: data)
            },
        ]
        if let retryShadow { payload["retryShadow"] = retryShadow }
        return payload
    }

    /// Reads the persistent history; safe to call from any thread (touches only the log).
    func persistentLogReader() -> () -> [String: Any] {
        let log = self.log
        return { Self.persistentLogJSON(log) }
    }

    /// The persistent history (all runs still on disk) with its metadata.
    func persistentLogJSON() -> [String: Any] { Self.persistentLogJSON(log) }

    private static func persistentLogJSON(_ log: DiagnosticLog?) -> [String: Any] {
        guard let log else { return ["available": false, "reason": "not_configured"] }
        log.flush()
        let read = log.read()
        return [
            "available": !read.unreadable,
            "note": "history: every persisted event, oldest first; incidents: connectivity/session/network/power/lifecycle only, kept longer",
            "status": log.status(read),
            "history": read.events,
            "incidents": read.incidents,
        ]
    }

    private func safeValue(_ value: Any??) -> DiagnosticValue? {
        guard let inner = value, let value = inner else { return nil }
        switch value {
        case let value as Bool: return .bool(value)
        case let value as Int: return .int(Int64(value))
        case let value as Int64: return .int(value)
        case let value as Int32: return .int(Int64(value))
        case let value as Double:
            guard value.isFinite, abs(value) < 9e18 else { return nil }
            return .int(Int64(value))
        case let value as String: return .string(token(value))
        default: return nil // only categorical facts are stored, never objects
        }
    }

    /// A short lowercase token. Values that contain an address or a .local hostname are replaced by
    /// "redacted": addresses never reach the persistent log or an export.
    func token(_ value: String) -> String {
        if value.range(of: #"\d{1,3}(\.\d{1,3}){3}"#, options: .regularExpression) != nil
            || value.contains("::") // compressed IPv6 (e.g. fe80::1); a clock time like 11:44:53 is not one
            || value.range(of: #"([0-9a-fA-F]{1,4}:){7}[0-9a-fA-F]{1,4}"#, options: .regularExpression) != nil
            || value.localizedCaseInsensitiveContains(".local") {
            return "redacted"
        }
        return String(value.lowercased().map { character in
            character.isASCII && (character.isLetter || character.isNumber || "_.-".contains(character)) ? character : "_"
        }.prefix(64))
    }
}
