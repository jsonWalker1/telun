import Foundation
import Network

// CONNECTIVITY DIAGNOSTICS V1
//
// Structured reasons for why a link to a peer failed or ended, and a per-peer record of each
// outage (start, failed reconnects, recovery). Diagnostics only: nothing here decides or changes
// connection behavior. Same vocabulary as the Android LinkDiagnostics.kt.

/// Why a link failed or ended. `unknown` whenever the context does not prove a more specific cause.
enum LinkReason: String, CaseIterable, Codable {
    case heartbeat
    case networkLost = "network_lost"
    case hostUnreachable = "host_unreachable"
    case networkUnreachable = "network_unreachable"
    case connectionRefused = "connection_refused"
    case connectTimeout = "connect_timeout"
    case peerClosed = "peer_closed"
    case readWriteError = "read_write_error"
    case handshakeTimeout = "handshake_timeout"
    case protocolError = "protocol_error"
    case authError = "auth_error"
    case localError = "local_error"
    case unknown

    var token: String { rawValue }

    /// A stored token this version does not know reads as `unknown` instead of dropping the record.
    init(from decoder: Decoder) throws {
        self = LinkReason(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// A failed outgoing connect, from Network.framework's POSIX error; anything else stays `unknown`.
func classifyConnectFailure(_ error: NWError?) -> LinkReason {
    guard case let .posix(code)? = error else { return .unknown }
    switch code {
    case .ECONNREFUSED: return .connectionRefused
    case .EHOSTUNREACH, .EHOSTDOWN: return .hostUnreachable
    case .ENETUNREACH, .ENETDOWN: return .networkUnreachable
    case .ETIMEDOUT: return .connectTimeout
    default: return .unknown
    }
}

/// PERSISTENT DIAGNOSTICS V1: the kind and code of a Network.framework error (e.g. "posix_65" =
/// EHOSTUNREACH), never its description text.
func nwErrorToken(_ error: NWError) -> String {
    switch error {
    case let .posix(code): return "posix_\(code.rawValue)"
    case let .dns(code): return "dns_\(code)"
    case let .tls(status): return "tls_\(status)"
    default: return "other"
    }
}

/// Why an established connection ended: a clean end of stream is the peer closing; a POSIX error
/// is a read/write failure (network down is reported as such); anything else stays `unknown`.
func classifyTransportEnd(_ error: NWError?) -> LinkReason {
    guard let error else { return .peerClosed }
    guard case let .posix(code) = error else { return .unknown }
    switch code {
    case .ENETDOWN, .ENETUNREACH: return .networkLost
    default: return .readWriteError
    }
}

enum OutageResolution: String, Codable {
    case open
    case recovered
    /// The previous app process ended while this outage was still open (found on the next start).
    case appRestarted = "app_restarted"
}

/// One outage of one peer: what ended the link, how many reconnects failed, how it ended.
struct OutageSummary: Codable, Equatable {
    var startedAtMs: Int64
    var reason: LinkReason
    var attempts: Int
    var lastResult: LinkReason?
    var endedAtMs: Int64?
    var resolution: OutageResolution
    /// The app process was restarted while this outage was open; it continued in the new process.
    var restartedDuringOutage: Bool? = nil

    /// Known only for an outage that recovered in the same process.
    var durationMs: Int64? { endedAtMs.map { $0 - startedAtMs } }

    func json() -> [String: Any] {
        var value: [String: Any] = [
            "startedAt": startedAtMs, "reason": reason.token, "attempts": attempts, "resolution": resolution.rawValue,
        ]
        if let lastResult { value["lastResult"] = lastResult.token }
        if let endedAtMs { value["endedAt"] = endedAtMs }
        if let durationMs { value["durationMs"] = durationMs }
        if restartedDuringOutage == true { value["restartedDuringOutage"] = true }
        return value
    }
}

/// Where the last outage per peer is kept so it survives an app restart (UserDefaults in the app).
protocol OutageStore: AnyObject {
    func all() -> [String: Data]
    func save(_ deviceID: String, _ summary: Data)
    func remove(_ deviceID: String)
}

/// The app's OutageStore: one small summary per peer, no addresses or content.
final class UserDefaultsOutageStore: OutageStore {
    private let defaults: UserDefaults
    private static let prefix = "diagnostics.outage."

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func all() -> [String: Data] {
        var result: [String: Data] = [:]
        for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix(Self.prefix) {
            if let data = value as? Data { result[String(key.dropFirst(Self.prefix.count))] = data }
        }
        return result
    }

    func save(_ deviceID: String, _ summary: Data) {
        defaults.set(summary, forKey: Self.prefix + deviceID)
    }

    func remove(_ deviceID: String) {
        defaults.removeObject(forKey: Self.prefix + deviceID)
    }
}

/// A link event worth one diagnostics entry (never one per heartbeat or per identical retry).
enum LinkEvent: Equatable {
    case outageStarted(deviceID: String, reason: LinkReason)
    case connectFailed(deviceID: String, result: LinkReason, attempts: Int)
    case recovered(deviceID: String, durationMs: Int64, attempts: Int)
}

/// Per-peer outage bookkeeping, fed from the existing connect/disconnect paths. An outage opens on
/// the first failure (a lost session, or a failed connect while none is open), counts failed
/// reconnects, and closes on the next authenticated session. It is persisted when it opens, on each
/// failure and when it closes - so a process killed mid-outage still leaves it open, and the next
/// process marks it `appRestarted`. If that peer then fails again before it connects, the restored
/// outage continues (same start, reason and attempts, flagged `restartedDuringOutage`) instead of
/// being replaced; if it connects first, the `appRestarted` record stays as the evidence. Callers
/// record only trusted peers. Main-actor only (like PairingCoordinator).
final class LinkOutageTracker {
    struct PeerLink: Equatable {
        var lastDisconnect: (reason: LinkReason, atMs: Int64)?
        /// nil reason = the last connect succeeded.
        var lastConnect: (result: LinkReason?, atMs: Int64)?
        var open: OutageSummary?

        static func == (lhs: PeerLink, rhs: PeerLink) -> Bool {
            lhs.lastDisconnect?.reason == rhs.lastDisconnect?.reason && lhs.lastDisconnect?.atMs == rhs.lastDisconnect?.atMs
                && lhs.lastConnect?.result == rhs.lastConnect?.result && lhs.lastConnect?.atMs == rhs.lastConnect?.atMs
                && lhs.open == rhs.open
        }
    }

    private let store: OutageStore
    private let now: () -> Int64
    private(set) var links: [String: PeerLink] = [:]
    private(set) var lastOutages: [String: OutageSummary] = [:]
    /// Outages the previous process left open, until this process connects to or loses that peer.
    private var restored: [String: OutageSummary] = [:]

    init(store: OutageStore, now: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.store = store
        self.now = now
        for (deviceID, data) in store.all() {
            guard var summary = try? JSONDecoder().decode(OutageSummary.self, from: data) else { continue }
            if summary.resolution == .open {
                summary.resolution = .appRestarted
                restored[deviceID] = summary
                persist(deviceID, summary)
            } else {
                lastOutages[deviceID] = summary
            }
        }
    }

    /// A new outage, or the one the previous process left open for this peer.
    private func openOutage(_ deviceID: String, at: Int64, reason: LinkReason) -> OutageSummary {
        if var resumed = restored.removeValue(forKey: deviceID) {
            resumed.resolution = .open
            resumed.restartedDuringOutage = true
            return resumed
        }
        return OutageSummary(startedAtMs: at, reason: reason, attempts: 0, lastResult: nil, endedAtMs: nil, resolution: .open)
    }

    func disconnected(_ deviceID: String, reason: LinkReason) -> [LinkEvent] {
        var link = links[deviceID] ?? PeerLink()
        let at = now()
        link.lastDisconnect = (reason, at)
        guard link.open == nil else {
            links[deviceID] = link
            return []
        }
        let open = openOutage(deviceID, at: at, reason: reason)
        link.open = open
        links[deviceID] = link
        persist(deviceID, open)
        return [.outageStarted(deviceID: deviceID, reason: reason)]
    }

    func connectFailed(_ deviceID: String, result: LinkReason) -> [LinkEvent] {
        var link = links[deviceID] ?? PeerLink()
        let at = now()
        var events: [LinkEvent] = []
        var current: OutageSummary
        if let open = link.open {
            current = open
        } else {
            current = openOutage(deviceID, at: at, reason: result)
            events.append(.outageStarted(deviceID: deviceID, reason: current.reason))
        }
        let previousResult = current.lastResult
        current.attempts += 1
        current.lastResult = result
        link.lastConnect = (result, at)
        link.open = current
        links[deviceID] = link
        // One event for the first failure, for a different failure, and for every tenth repeat;
        // the stored summary always has the current count.
        if current.attempts == 1 || previousResult != result || current.attempts % 10 == 0 {
            events.append(.connectFailed(deviceID: deviceID, result: result, attempts: current.attempts))
        }
        persist(deviceID, current)
        return events
    }

    func connected(_ deviceID: String) -> [LinkEvent] {
        var link = links[deviceID] ?? PeerLink()
        let at = now()
        let open = link.open
        link.lastConnect = (nil, at)
        link.open = nil
        links[deviceID] = link
        restored.removeValue(forKey: deviceID) // its appRestarted record stays as the last outage
        guard var recovered = open else { return [] }
        recovered.endedAtMs = at
        recovered.resolution = .recovered
        persist(deviceID, recovered)
        return [.recovered(deviceID: deviceID, durationMs: recovered.durationMs ?? 0, attempts: recovered.attempts)]
    }

    /// The device was forgotten: nothing about it is kept or exported any more.
    func forget(_ deviceID: String) {
        links.removeValue(forKey: deviceID)
        lastOutages.removeValue(forKey: deviceID)
        restored.removeValue(forKey: deviceID)
        store.remove(deviceID)
    }

    private func persist(_ deviceID: String, _ summary: OutageSummary) {
        lastOutages[deviceID] = summary
        if let data = try? JSONEncoder().encode(summary) { store.save(deviceID, data) }
    }
}

/// One peer's connectivity, as exported (schema 2). Ids are 8-character prefixes; no addresses.
struct PeerLinkReport {
    let deviceID: String
    let state: String
    let lastReceivedAgeMs: Int64?
    let reconnectAttempts: Int
    let link: LinkOutageTracker.PeerLink?
    let lastOutage: OutageSummary?

    func json() -> [String: Any] {
        var value: [String: Any] = [
            "peer": String(deviceID.prefix(8)), "state": state, "reconnectAttempts": reconnectAttempts,
        ]
        if let lastReceivedAgeMs { value["lastReceivedAgeMs"] = lastReceivedAgeMs }
        if let disconnect = link?.lastDisconnect {
            value["lastDisconnect"] = ["reason": disconnect.reason.token, "at": disconnect.atMs]
        }
        if let connect = link?.lastConnect {
            value["lastConnect"] = ["result": connect.result?.token ?? "ok", "at": connect.atMs]
        }
        if let open = link?.open { value["openOutage"] = open.json() }
        if let lastOutage { value["lastOutage"] = lastOutage.json() }
        return value
    }
}
