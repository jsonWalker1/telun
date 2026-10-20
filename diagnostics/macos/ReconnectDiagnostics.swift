import CryptoKit
import Foundation

// RECONNECT DIAGNOSTICS (macOS): discovery presence of trusted peers and why a trusted peer is
// not dialled. Observation only - nothing here decides whether to dial; the reasons mirror
// ReconnectPlanner.discoveryDialTargets exactly (a nil reason <=> the planner dials the peer).
// Endpoints are recorded as kinds, counts and an 8-hex hash of the hosts, never addresses or hostnames.

/// Why the discovery planner does not dial `peerID` now; nil when it does dial it.
func reconnectSkipReason(
    localDeviceID: String,
    peerID: String,
    trusted: Bool,
    state: PeerConnectionState,
    /// Any session of the peer exists (identified or a pending dial) - PeerSessionManager.isBusy.
    sessionBusy: Bool,
    backoffPending: Bool,
    presence: PeerPresence?
) -> String? {
    if !trusted { return "not_trusted" }
    if state == .connected { return "connected" }
    if sessionBusy { return "handshake_in_progress" }
    if backoffPending { return "backoff_pending" }
    guard let presence else { return "not_discovered" }
    if presence.endpoints.isEmpty { return "no_endpoints" }
    if localDeviceID >= peerID { return "peer_dials" } // only the lower deviceID dials from discovery
    return nil
}

/// Keeps the last skip reason per peer so a reason is recorded when it starts, not on every
/// discovery callback. A dial (nil) or "connected" resets it silently; "connected" is never recorded.
final class ReconnectDecisionLog {
    private var last: [String: String?] = [:]

    func changes(_ reasons: [String: String?]) -> [(peer: String, reason: String)] {
        var out: [(peer: String, reason: String)] = []
        for (peer, reason) in reasons.sorted(by: { $0.key < $1.key }) {
            let previous = last[peer] ?? nil
            last[peer] = .some(reason)
            if let reason, reason != "connected", reason != previous { out.append((peer, reason)) }
        }
        for peer in last.keys where reasons[peer] == nil { last[peer] = nil }
        return out
    }
}

struct PresenceChange: Equatable {
    let peer: String
    let event: String
    let endpointKinds: String
    let endpointCount: Int
    /// 8-hex SHA-256 of the advertised hosts: shows THAT a host changed (e.g. a new mDNS hostname
    /// under the same service name), never the host itself.
    var endpointsHash: String = "none"
}

func endpointsHash(_ hosts: [String]) -> String {
    hosts.isEmpty ? "none" : SHA256.hash(data: Data(hosts.sorted().joined(separator: "\n").utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
}

/// Presence of trusted peers only (other devices on the network are never recorded).
final class PresenceTracker {
    private var known: [String: (kinds: String, count: Int, hash: String)] = [:]

    func update(trusted: Set<String>, presence: [String: PeerPresence]) -> [PresenceChange] {
        var now: [String: (kinds: String, count: Int, hash: String)] = [:]
        for (peer, item) in presence where trusted.contains(peer) {
            let kinds = Set(item.endpoints.map { classifyEndpoint($0.host) }).sorted().joined(separator: "+")
            now[peer] = (kinds.isEmpty ? "none" : kinds, item.endpoints.count, endpointsHash(item.endpoints.map(\.host)))
        }
        var changes: [PresenceChange] = []
        for (peer, signature) in now.sorted(by: { $0.key < $1.key }) {
            if let previous = known[peer] {
                if previous != signature {
                    changes.append(PresenceChange(peer: peer, event: "peer_endpoints_changed", endpointKinds: signature.kinds,
                                                  endpointCount: signature.count, endpointsHash: signature.hash))
                }
            } else {
                changes.append(PresenceChange(peer: peer, event: "peer_found", endpointKinds: signature.kinds,
                                              endpointCount: signature.count, endpointsHash: signature.hash))
            }
        }
        for peer in known.keys.sorted() where now[peer] == nil {
            changes.append(PresenceChange(peer: peer, event: "peer_lost", endpointKinds: "none", endpointCount: 0))
        }
        known = now
        return changes
    }
}

/// What the persistent log gets for discovery presence (see PresenceDebouncer).
enum PresenceRecord: Equatable {
    /// One change, recorded as it is. `delayedMs` > 0 when it was held back during a quiet period.
    case change(PresenceChange, delayedMs: Int64)
    /// Several changes of one peer merged into one entry.
    case flapping(PresenceFlapSummary)
}

struct PresenceFlapSummary: Equatable {
    let peer: String
    /// Changes merged into this entry (found + lost + endpointsChanged).
    let changes: Int
    let found: Int
    let lost: Int
    let endpointsChanged: Int
    /// From the first to the last merged change.
    let spanMs: Int64
    /// The last observed change: the peer's state when the entry was written.
    let final: PresenceChange
}

/// DIAGNOSTICS ONLY: keeps discovery flapping (a peer lost / found every few seconds, measured
/// ~19 entries a minute overnight) from rotating the bounded persistent log. It sits between
/// PresenceTracker and the log: discovery, presence, reconnect and dial decisions never see it.
///
/// Per peer: a change after `quietMs` without a recorded change is recorded at once (a real,
/// stable change is never delayed). Changes within `quietMs` of the last recorded one are held
/// and written as ONE entry once the peer has been quiet for `quietMs` - the change itself when it
/// was a single one, else a `peer_flapping` summary (count, span, final state). Continuous flapping
/// writes a summary at most every `maxWindowMs`. Nothing is dropped without being counted.
final class PresenceDebouncer {
    let quietMs: Int64
    let maxWindowMs: Int64

    private struct Pending {
        let firstMs: Int64
        var lastMs: Int64
        var changes: [PresenceChange]
    }

    private var lastRecordedMs: [String: Int64] = [:]
    private var pending: [String: Pending] = [:]

    init(quietMs: Int64 = 30_000, maxWindowMs: Int64 = 300_000) {
        self.quietMs = quietMs
        self.maxWindowMs = maxWindowMs
    }

    func offer(_ changes: [PresenceChange], nowMs: Int64) -> [PresenceRecord] {
        // Held entries already due are written first (a late timer must not merge a new change into them).
        var out = flushDue(nowMs: nowMs)
        for change in changes {
            if var held = pending[change.peer] {
                held.lastMs = nowMs
                held.changes.append(change)
                pending[change.peer] = held
            } else if let last = lastRecordedMs[change.peer], nowMs - last < quietMs {
                pending[change.peer] = Pending(firstMs: nowMs, lastMs: nowMs, changes: [change])
            } else {
                lastRecordedMs[change.peer] = nowMs
                out.append(.change(change, delayedMs: 0))
            }
        }
        return out + flushDue(nowMs: nowMs)
    }

    /// Held changes whose peer has been quiet long enough (or whose window is full).
    func flushDue(nowMs: Int64) -> [PresenceRecord] {
        flush(nowMs: nowMs) { nowMs - $0.lastMs >= quietMs || nowMs - $0.firstMs >= maxWindowMs }
    }

    /// Everything held (app stop): written now, nothing is lost silently.
    func flushAll(nowMs: Int64) -> [PresenceRecord] {
        flush(nowMs: nowMs) { _ in true }
    }

    /// When the next held entry is due; nil when nothing is held.
    func nextFlushDelayMs(nowMs: Int64) -> Int64? {
        pending.values.map { max(0, min($0.lastMs + quietMs, $0.firstMs + maxWindowMs) - nowMs) }.min()
    }

    private func flush(nowMs: Int64, where due: (Pending) -> Bool) -> [PresenceRecord] {
        var out: [PresenceRecord] = []
        for (peer, held) in pending.sorted(by: { $0.key < $1.key }) where due(held) {
            pending[peer] = nil
            lastRecordedMs[peer] = held.lastMs // the entry describes the peer as of its last change
            if held.changes.count == 1, let only = held.changes.first {
                out.append(.change(only, delayedMs: nowMs - held.firstMs))
            } else if let final = held.changes.last {
                out.append(.flapping(PresenceFlapSummary(
                    peer: peer,
                    changes: held.changes.count,
                    found: held.changes.filter { $0.event == "peer_found" }.count,
                    lost: held.changes.filter { $0.event == "peer_lost" }.count,
                    endpointsChanged: held.changes.filter { $0.event == "peer_endpoints_changed" }.count,
                    spanMs: held.lastMs - held.firstMs,
                    final: final
                )))
            }
        }
        return out
    }
}

/// DIAGNOSTICS ONLY: keeps the per-attempt events of a peer that stays unreachable (measured
/// overnight: a sleeping Mac dialled by the other Mac at every dark wake - ~240 connect timeouts,
/// ~410 skipped, ~290 scheduled - rotated the bounded log) from pushing real history out. Connection
/// behaviour never sees it: it only decides which already-produced events are written.
///
/// Per peer, since its last success (session authenticated / link recovered): the first
/// `detailedAttempts` attempt cycles (counted at `connect/attempt_started`) are written in full;
/// after that the per-attempt events are counted, not written, and one `diagnostics/attempts_suppressed`
/// summary is written at least every `summaryEveryMs` and when the peer connects again. Events that
/// are not per-attempt noise (outages, sessions, heartbeat, discovery...) are always written.
final class AttemptNoiseFilter {
    static let noisy: Set<String> = [
        "connect/attempt_started", "connect/timeout", "connect/tcp_failed", "attempt/finished", "attempt/route",
        "reconnect/scheduled", "reconnect/attempt", "reconnect/skipped", "session/ended_before_auth", "link/connect_failed",
    ]
    static let successes: Set<String> = ["session/authenticated", "link/recovered"]

    struct Summary: Equatable {
        let peer: String
        let attempts: Int
        let suppressed: Int
        let spanMs: Int64
        /// The most frequent suppressed events ("category_event" -> count), at most 6.
        let counts: [String: Int]
        let reason: String
    }

    let detailedAttempts: Int
    let summaryEveryMs: Int64

    private struct PeerState {
        var attempts = 0
        var suppressedAttempts = 0
        var suppressed = 0
        var counts: [String: Int] = [:]
        var windowStartMs: Int64?
    }

    private var peers: [String: PeerState] = [:]

    init(detailedAttempts: Int = 3, summaryEveryMs: Int64 = 600_000) {
        self.detailedAttempts = detailedAttempts
        self.summaryEveryMs = summaryEveryMs
    }

    /// Whether to write this event, and summaries to write before it.
    func offer(category: String, event: String, peer: String?, nowMs: Int64) -> (write: Bool, summaries: [Summary]) {
        guard let peer else { return (true, []) }
        let key = "\(category)/\(event)"
        if Self.successes.contains(key) {
            let summary = flush(peer: peer, nowMs: nowMs, reason: "connected")
            peers[peer] = nil
            return (true, summary.map { [$0] } ?? [])
        }
        guard Self.noisy.contains(key) else { return (true, []) }
        var state = peers[peer] ?? PeerState()
        if key == "connect/attempt_started" { state.attempts += 1 }
        guard state.attempts > detailedAttempts else {
            peers[peer] = state
            return (true, [])
        }
        var summaries: [Summary] = []
        if let start = state.windowStartMs, nowMs - start >= summaryEveryMs {
            peers[peer] = state
            if let summary = flush(peer: peer, nowMs: nowMs, reason: "periodic") { summaries.append(summary) }
            state = peers[peer] ?? state
        }
        if state.windowStartMs == nil { state.windowStartMs = nowMs }
        if key == "connect/attempt_started" { state.suppressedAttempts += 1 }
        state.suppressed += 1
        state.counts["\(category)_\(event)", default: 0] += 1
        peers[peer] = state
        return (false, summaries)
    }

    /// App stop: a summary for every peer with suppressed events.
    func flushAll(nowMs: Int64) -> [Summary] {
        peers.keys.sorted().compactMap { flush(peer: $0, nowMs: nowMs, reason: "stopped") }
    }

    private func flush(peer: String, nowMs: Int64, reason: String) -> Summary? {
        guard var state = peers[peer], state.suppressed > 0, let start = state.windowStartMs else { return nil }
        let top = state.counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(6)
        let summary = Summary(peer: peer, attempts: state.suppressedAttempts, suppressed: state.suppressed,
                              spanMs: nowMs - start, counts: Dictionary(uniqueKeysWithValues: top.map { ($0.key, $0.value) }),
                              reason: reason)
        state.suppressed = 0
        state.suppressedAttempts = 0
        state.counts = [:]
        state.windowStartMs = nil
        peers[peer] = state
        return summary
    }
}
