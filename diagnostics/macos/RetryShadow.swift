import CryptoKit
import Foundation
import Network

// R3a ADAPTIVE RETRY POLICY - SHADOW MODE
//
// A candidate retry policy evaluated next to the real reconnect logic. It only PREDICTS: nothing
// here starts, delays, cancels or reorders a connection attempt, and no verdict is ever read back by
// the connection code. Real attempts and outcomes keep coming from the existing code paths; what
// this file records is labelled "shadow" (diagnostic events) or "predicted" (export) so it can never
// be mistaken for an executed action. Same semantics as Android RetryShadow.kt.

/// Why an attempt failed, as far as the evidence goes. A timeout is not proof the peer is off.
enum RetryFailureClass: String, CaseIterable {
    /// Timeout or host/network unreachable: the peer did not answer on the route we used.
    case unreachable
    /// The peer's host answered but refused the port.
    case refused
    /// Confirmed: the peer presented a different key than the one pinned for its deviceId.
    case identityMismatch = "identity_mismatch"
    /// Authentication or handshake failed without proof of an identity change.
    case authUnclear = "auth_unclear"
    case `protocol`
    /// This device failed (listener, local I/O): says nothing about the peer.
    case local
    /// Closed, reset, read/write error or no classification: treated like `unreachable`.
    case unknown

    var token: String { rawValue }
}

func retryFailureClass(_ reason: LinkReason, identityMismatch: Bool) -> RetryFailureClass {
    switch reason {
    case .connectTimeout, .hostUnreachable, .networkUnreachable: return .unreachable
    case .connectionRefused: return .refused
    case .authError: return identityMismatch ? .identityMismatch : .authUnclear
    case .handshakeTimeout: return .authUnclear
    case .protocolError: return .protocol
    case .localError: return .local
    case .heartbeat, .networkLost, .peerClosed, .readWriteError, .unknown: return .unknown
    }
}

/// What started a real attempt, or a significant event that may justify retrying earlier.
enum RetryTrigger: String, CaseIterable {
    case appStart = "app_start"
    case presence
    case sessionLost = "session_lost"
    case backoff
    case user
    /// A Wi-Fi default network became available (Android only; macOS has no path observation yet).
    case network

    var token: String { rawValue }
}

struct RetryPolicyConfig: Equatable {
    /// unreachable / unknown / auth_unclear failures in a burst before deferring (candidates 5 and 10).
    var burstLimit: Int
    var refusedBurst: Int
    var protocolBurst = 3
    /// Failures allowed after a significant event resumes a deferred peer.
    var miniBurst = 3
    var probeFirstHourMs: Int64 = 5 * 60_000
    var probeLaterMs: Int64 = 15 * 60_000
    var protocolProbeMs: Int64 = 30 * 60_000
    /// Probe intervals vary by +/- this fraction (jitter against synchronised retries).
    var jitterFraction = 0.2
    var triggerCoalesceMs: Int64 = 30_000
    var userMinIntervalMs: Int64 = 5_000

    init(burstLimit: Int) {
        self.burstLimit = burstLimit
        self.refusedBurst = max(2, burstLimit / 2)
    }

    var name: String { "l\(burstLimit)" }

    func burst(for failureClass: RetryFailureClass) -> Int {
        switch failureClass {
        case .refused: return refusedBurst
        case .protocol: return protocolBurst
        default: return burstLimit
        }
    }

    static let candidates = [RetryPolicyConfig(burstLimit: 5), RetryPolicyConfig(burstLimit: 10)]
}

enum ShadowMode: String {
    /// Nothing failing (connected, or nothing known yet).
    case idle
    /// Failing, within the burst: every attempt allowed.
    case burst
    /// Burst exhausted without improvement: only probes and significant events allowed.
    case deferred
    /// Confirmed identity mismatch: only an explicit user request allowed.
    case blocked
}

struct ShadowPeerState: Equatable {
    var mode: ShadowMode = .idle
    /// Consecutive failed attempts since the last ACTIVE session.
    var failures = 0
    /// Failures in the current burst.
    var burstFailures = 0
    /// Burst size override (mini-burst after an event); nil = the failure class's burst.
    var burstCap: Int?
    var lastClass: RetryFailureClass?
    var deferredSinceMs: Int64?
    var nextProbeAtMs: Int64?
    var lastTriggerAtMs: Int64?
    var lastUserAtMs: Int64?
    /// One attempt allowed after an app restart in deferred (never assumes the peer is back).
    var restartGrant = false

    func json() -> [String: Any] {
        var value: [String: Any] = ["mode": mode.rawValue, "failures": failures, "burstFailures": burstFailures]
        if let burstCap { value["burstCap"] = burstCap }
        if let lastClass { value["lastClass"] = lastClass.token }
        if let deferredSinceMs { value["deferredSince"] = deferredSinceMs }
        if let nextProbeAtMs { value["nextProbeAt"] = nextProbeAtMs }
        return value
    }

    /// Restores what a restart must keep; trigger/user timestamps start fresh.
    static func from(_ data: Data) -> ShadowPeerState? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let mode = (json["mode"] as? String).flatMap(ShadowMode.init(rawValue:)) else { return nil }
        var state = ShadowPeerState(mode: mode)
        state.failures = json["failures"] as? Int ?? 0
        state.burstFailures = json["burstFailures"] as? Int ?? 0
        state.burstCap = json["burstCap"] as? Int
        state.lastClass = (json["lastClass"] as? String).flatMap(RetryFailureClass.init(rawValue:))
        state.deferredSinceMs = (json["deferredSince"] as? NSNumber)?.int64Value
        state.nextProbeAtMs = (json["nextProbeAt"] as? NSNumber)?.int64Value
        return state
    }
}

enum RetryInput: Equatable {
    /// An established (authenticated) session of this peer ended.
    case sessionLost
    case attemptStarted(RetryTrigger)
    case attemptFailed(RetryFailureClass)
    /// Authenticated session AND the first message after authentication (evidence of traffic).
    case active
    /// A significant event (presence change, network) that may justify retrying early.
    case event(RetryTrigger)
    /// The app process started with this persisted state.
    case restarted
}

/// The policy's verdict on a REAL attempt that is happening anyway.
enum ShadowVerdict { case allow, deny, none }

enum ShadowTransition: String { case burstStarted = "burst_started", deferred, blocked, resumed, coalesced, reset }

struct RetryStep: Equatable {
    var state: ShadowPeerState
    var verdict: ShadowVerdict
    var transition: ShadowTransition?
}

/// The candidate policy as one pure function: no clock, no randomness, no I/O of its own.
enum ShadowRetryPolicy {
    /// `jitter` in [-1, 1], supplied by the caller (deterministic in tests).
    static func step(_ config: RetryPolicyConfig, _ state: ShadowPeerState, _ input: RetryInput, nowMs: Int64, jitter: Double) -> RetryStep {
        switch input {
        case .sessionLost:
            return RetryStep(state: ShadowPeerState(mode: .burst), verdict: .none, transition: .burstStarted)
        case let .attemptStarted(trigger):
            return attempt(config, state, trigger, nowMs, jitter)
        case let .attemptFailed(failureClass):
            return failed(config, state, failureClass, nowMs, jitter)
        case .active:
            if state.mode == .idle && state.failures == 0 { return RetryStep(state: state, verdict: .none, transition: nil) }
            return RetryStep(state: ShadowPeerState(), verdict: .none, transition: .reset)
        case .event:
            return event(config, state, nowMs)
        case .restarted:
            var next = state
            next.restartGrant = state.mode == .deferred
            next.lastTriggerAtMs = nil
            next.lastUserAtMs = nil
            return RetryStep(state: next, verdict: .none, transition: nil)
        }
    }

    private static func attempt(_ config: RetryPolicyConfig, _ state: ShadowPeerState, _ trigger: RetryTrigger, _ nowMs: Int64, _ jitter: Double) -> RetryStep {
        if trigger == .user {
            if let last = state.lastUserAtMs, nowMs - last < config.userMinIntervalMs {
                return RetryStep(state: state, verdict: .deny, transition: nil)
            }
            var next = state
            next.lastUserAtMs = nowMs
            let resumes = state.mode == .deferred || state.mode == .blocked
            if resumes {
                next.mode = .burst
                next.burstFailures = 0
                next.burstCap = nil
                next.restartGrant = false
            }
            return RetryStep(state: next, verdict: .allow, transition: resumes ? .resumed : nil)
        }
        switch state.mode {
        case .idle, .burst:
            return RetryStep(state: state, verdict: .allow, transition: nil)
        case .blocked:
            return RetryStep(state: state, verdict: .deny, transition: nil)
        case .deferred:
            var next = state
            if state.restartGrant {
                next.restartGrant = false
                return RetryStep(state: next, verdict: .allow, transition: nil)
            }
            if let probe = state.nextProbeAtMs, nowMs < probe {
                return RetryStep(state: state, verdict: .deny, transition: nil)
            }
            next.nextProbeAtMs = nowMs + probeInterval(config, state, nowMs: nowMs, jitter: jitter)
            return RetryStep(state: next, verdict: .allow, transition: nil)
        }
    }

    private static func failed(_ config: RetryPolicyConfig, _ state: ShadowPeerState, _ failureClass: RetryFailureClass, _ nowMs: Int64, _ jitter: Double) -> RetryStep {
        if failureClass == .local { return RetryStep(state: state, verdict: .none, transition: nil) }
        var next = state
        next.failures += 1
        next.lastClass = failureClass
        if failureClass == .identityMismatch {
            next.mode = .blocked
            next.burstFailures = 0
            next.burstCap = nil
            next.nextProbeAtMs = nil
            next.restartGrant = false
            return RetryStep(state: next, verdict: .none, transition: state.mode == .blocked ? nil : .blocked)
        }
        switch state.mode {
        case .blocked, .deferred:
            return RetryStep(state: next, verdict: .none, transition: nil)
        case .idle, .burst:
            let burstFailures = state.burstFailures + 1
            let cap = state.burstCap ?? config.burst(for: failureClass)
            if burstFailures < cap {
                next.mode = .burst
                next.burstFailures = burstFailures
                return RetryStep(state: next, verdict: .none, transition: nil)
            }
            next.mode = .deferred
            next.burstFailures = 0
            next.burstCap = nil
            next.deferredSinceMs = state.deferredSinceMs ?? nowMs
            next.nextProbeAtMs = nowMs + probeInterval(config, next, nowMs: nowMs, jitter: jitter)
            return RetryStep(state: next, verdict: .none, transition: .deferred)
        }
    }

    private static func event(_ config: RetryPolicyConfig, _ state: ShadowPeerState, _ nowMs: Int64) -> RetryStep {
        guard state.mode == .deferred else { return RetryStep(state: state, verdict: .none, transition: nil) }
        if let last = state.lastTriggerAtMs, nowMs - last < config.triggerCoalesceMs {
            return RetryStep(state: state, verdict: .none, transition: .coalesced)
        }
        var next = state
        next.mode = .burst
        next.burstFailures = 0
        next.burstCap = config.miniBurst
        next.lastTriggerAtMs = nowMs
        return RetryStep(state: next, verdict: .none, transition: .resumed)
    }

    static func probeInterval(_ config: RetryPolicyConfig, _ state: ShadowPeerState, nowMs: Int64, jitter: Double) -> Int64 {
        let base: Int64
        if state.lastClass == .protocol {
            base = config.protocolProbeMs
        } else if nowMs - (state.deferredSinceMs ?? nowMs) < 60 * 60_000 {
            base = config.probeFirstHourMs
        } else {
            base = config.probeLaterMs
        }
        return Int64(Double(base) * (1.0 + config.jitterFraction * min(max(jitter, -1), 1)))
    }
}

// MARK: - Attempt journal: network facts (macOS)

/// Attempts kept per peer in the in-memory journal (oldest dropped first).
let attemptJournalLimit = 50

/// The kind of an endpoint literal, without resolving it (same categories as Android).
func classifyEndpoint(_ host: String?) -> String {
    guard let host, !host.isEmpty else { return "unknown" }
    let parts = host.split(separator: ".", omittingEmptySubsequences: false)
    let octets = parts.compactMap { part -> Int? in
        guard (1...3).contains(part.count), let value = Int(part), (0...255).contains(value) else { return nil }
        return value
    }
    if parts.count == 4 && octets.count == 4 {
        let (a, b) = (octets[0], octets[1])
        if a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) { return "ipv4_private" }
        if a == 169 && b == 254 { return "ipv4_link_local" }
        if a == 100 && (64...127).contains(b) { return "ipv4_cgnat" }
        return "ipv4_other"
    }
    if host.contains(":") {
        let lower = host.lowercased()
        if lower.hasPrefix("fe80") { return "ipv6_link_local" }
        if lower.hasPrefix("fc") || lower.hasPrefix("fd") { return "ipv6_ula" }
        return "ipv6_other"
    }
    return "hostname"
}

/// A pseudonym of a session id: the same on both peers (they share the id), never the id itself.
func sessionPseudonym(_ sessionID: String?) -> String? {
    guard let sessionID, !sessionID.isEmpty else { return nil }
    return SHA256.hash(data: Data(sessionID.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
}

struct AttemptRoute: Equatable {
    var type: String
    var evidence: String
    /// Kind of the address the connection actually resolved to (never the address), when known.
    var resolvedEndpoint: String?
}

/// The interface type of a path, by evidence only; anything not reported by the path is "unknown".
func routeType(satisfied: Bool, wifi: Bool, wired: Bool, cellular: Bool, loopback: Bool, other: Bool) -> String {
    guard satisfied else { return "no_path" }
    let matches = [(wifi, "wifi"), (wired, "ethernet"), (cellular, "cellular"), (loopback, "loopback"), (other, "other")].filter(\.0)
    return matches.count == 1 ? matches[0].1 : "unknown"
}

/// The route a connection uses (or tried), from its current path. Nil path = unknown.
func attemptRoute(_ path: NWPath?, evidence: String) -> AttemptRoute {
    guard let path else { return AttemptRoute(type: "unknown", evidence: "none") }
    let type = routeType(
        satisfied: path.status == .satisfied,
        wifi: path.usesInterfaceType(.wifi),
        wired: path.usesInterfaceType(.wiredEthernet),
        cellular: path.usesInterfaceType(.cellular),
        loopback: path.usesInterfaceType(.loopback),
        other: path.usesInterfaceType(.other)
    )
    var resolved: String?
    if case let .hostPort(host, _)? = path.remoteEndpoint {
        switch host {
        case let .ipv4(address): resolved = classifyEndpoint("\(address)")
        case let .ipv6(address): resolved = classifyEndpoint("\(address)")
        default: resolved = "hostname"
        }
    }
    return AttemptRoute(type: type, evidence: evidence, resolvedEndpoint: resolved)
}

/// Route evidence of an established connection outranks evidence gathered while it was attempted.
func routeShouldReplace(_ current: AttemptRoute?, _ candidate: AttemptRoute) -> Bool {
    let unevidenced: Set<String> = ["unknown", "no_path"]
    guard let current, !unevidenced.contains(current.type) else { return true }
    if unevidenced.contains(candidate.type) { return false }
    return ["socket_local_address", "connected_path"].contains(candidate.evidence)
}

/// Persisted shadow state per (variant, peer); written only when the mode changes.
protocol ShadowStore: AnyObject {
    func all() -> [String: Data]
    func save(_ key: String, _ value: Data) throws
    func remove(_ key: String) throws
}

/// Counts persistent diagnostic writes (attempts and failures) without changing what is written.
final class DiagnosticWriteCounter {
    private(set) var writes: Int64 = 0
    private(set) var failures: Int64 = 0

    func count(_ write: () throws -> Void) rethrows {
        writes += 1
        do {
            try write()
        } catch {
            failures += 1
            throw error
        }
    }
}

/// The OutageStore with its writes counted (R3a measures today's write volume).
final class CountingOutageStore: OutageStore {
    private let delegate: OutageStore
    private let counter: DiagnosticWriteCounter

    init(_ delegate: OutageStore, counter: DiagnosticWriteCounter) {
        self.delegate = delegate
        self.counter = counter
    }

    func all() -> [String: Data] { delegate.all() }
    func save(_ deviceID: String, _ summary: Data) { counter.count { delegate.save(deviceID, summary) } }
    func remove(_ deviceID: String) { counter.count { delegate.remove(deviceID) } }
}

final class UserDefaultsShadowStore: ShadowStore {
    private let defaults: UserDefaults
    private static let prefix = "diagnostics.shadow."

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func all() -> [String: Data] {
        var result: [String: Data] = [:]
        for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix(Self.prefix) {
            if let data = value as? Data { result[String(key.dropFirst(Self.prefix.count))] = data }
        }
        return result
    }

    func save(_ key: String, _ value: Data) { defaults.set(value, forKey: Self.prefix + key) }
    func remove(_ key: String) { defaults.removeObject(forKey: Self.prefix + key) }
}

/// Feeds real observations to every candidate policy and keeps the comparison. Main-actor only
/// (like PairingCoordinator). Records a diagnostics event only when a candidate changes mode
/// (deferred / blocked / resumed / reset), never per repeated failure.
/// One attempt as written to the persistent log (categories and numbers only).
struct AttemptLogEntry {
    let peer: String
    let event: String
    let n: Int
    let result: String
    let session: String?
    let durationMs: Int64
    let facts: [String: Any?]
}

final class RetryShadow {
    /// Real, observed counts per peer (identical for every candidate).
    private final class Actual {
        var attempts = 0
        var attemptsByTrigger: [RetryTrigger: Int] = [:]
        var failures = 0
        var failuresByClass: [RetryFailureClass: Int] = [:]
        var sessionsLost = 0
        var activeRecoveries = 0
        var incidentStartMs: Int64?
        var lastTimeToActiveMs: Int64?
        var incidentEventsAtStart: Int64 = 0
        var incidentWritesAtStart: Int64 = 0
        var lastIncidentEvents: Int64?
        var lastIncidentWrites: Int64?
        var significantEvents: [RetryTrigger: Int] = [:]
    }

    /// One candidate's predictions for one peer.
    private final class Predicted {
        var state = ShadowPeerState()
        var allow = 0
        var deny = 0
        var transitions: [ShadowTransition: Int] = [:]
        var deferredMs: Int64 = 0
        var modeSinceMs: Int64?
    }

    /// One real outgoing attempt. Stages are set only from observed events; `result` stays nil
    /// (exported as "pending") until a final outcome is observed - never reported as successful.
    private final class AttemptRecord {
        let n: Int
        let trigger: RetryTrigger
        let startedAtMs: Int64
        let startedMono: Int64
        let endpointKind: String
        let endpointIndex: Int?
        let endpointCount: Int?
        let predicted: [String: ShadowVerdict]
        var route: AttemptRoute?
        var transportMono: Int64?
        var authenticatedMono: Int64?
        var activeMono: Int64?
        var endedMono: Int64?
        var endedAtMs: Int64?
        var result: String?
        var failureClass: RetryFailureClass?
        var reason: LinkReason?
        var session: String?

        init(n: Int, trigger: RetryTrigger, startedAtMs: Int64, startedMono: Int64, endpointKind: String,
             endpointIndex: Int?, endpointCount: Int?, predicted: [String: ShadowVerdict]) {
            self.n = n
            self.trigger = trigger
            self.startedAtMs = startedAtMs
            self.startedMono = startedMono
            self.endpointKind = endpointKind
            self.endpointIndex = endpointIndex
            self.endpointCount = endpointCount
            self.predicted = predicted
        }
    }

    private let store: ShadowStore
    private let writes: DiagnosticWriteCounter
    private let mono: () -> Int64
    private let journalLimit: Int
    private var journals: [String: [AttemptRecord]] = [:]
    private var attemptSeq = 0
    private let diagnosticsTotal: () -> Int64
    private let record: (_ event: String, _ outcome: String, _ peer: String, _ attempts: Int?) -> Void
    /// PERSISTENT DIAGNOSTICS V1: called once when an attempt gets its final result ("finished") and
    /// again if route evidence arrives after it ("route"). Observed facts only - no predictions.
    private let onAttempt: ((AttemptLogEntry) -> Void)?
    private let now: () -> Int64
    private let jitter: () -> Double
    private let configs: [RetryPolicyConfig]
    private var actual: [String: Actual] = [:]
    private var predicted: [String: [String: Predicted]] = [:]
    private var presence: [String: [String]] = [:]
    private var localFaults = 0
    private var storeFailures = 0

    init(
        store: ShadowStore,
        writes: DiagnosticWriteCounter,
        diagnosticsTotal: @escaping () -> Int64,
        record: @escaping (_ event: String, _ outcome: String, _ peer: String, _ attempts: Int?) -> Void,
        now: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        jitter: @escaping () -> Double = { Double.random(in: -1...1) },
        configs: [RetryPolicyConfig] = RetryPolicyConfig.candidates,
        mono: @escaping () -> Int64 = { Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000) },
        journalLimit: Int = attemptJournalLimit,
        onAttempt: ((AttemptLogEntry) -> Void)? = nil
    ) {
        self.onAttempt = onAttempt
        self.mono = mono
        self.journalLimit = journalLimit
        self.store = store
        self.writes = writes
        self.diagnosticsTotal = diagnosticsTotal
        self.record = record
        self.now = now
        self.jitter = jitter
        self.configs = configs
        for (key, data) in store.all() {
            guard let dot = key.firstIndex(of: ".") else { continue }
            let variant = String(key[..<dot])
            let peer = String(key[key.index(after: dot)...])
            guard let config = configs.first(where: { $0.name == variant }), let state = ShadowPeerState.from(data) else { continue }
            let p = predictedFor(peer, config)
            p.state = ShadowRetryPolicy.step(config, state, .restarted, nowMs: now(), jitter: 0).state
            p.modeSinceMs = now()
        }
    }

    func sessionLost(_ peer: String) {
        let a = actualFor(peer)
        a.sessionsLost += 1
        startIncident(a)
        apply(peer, .sessionLost)
    }

    /// A real attempt started. Returns its journal number.
    @discardableResult
    func attemptStarted(_ peer: String, trigger: RetryTrigger, endpointKind: String = "unknown",
                        endpointIndex: Int? = nil, endpointCount: Int? = nil) -> Int {
        let a = actualFor(peer)
        a.attempts += 1
        a.attemptsByTrigger[trigger, default: 0] += 1
        let verdicts = apply(peer, .attemptStarted(trigger))
        attemptSeq += 1
        var journal = journals[peer] ?? []
        journal.append(AttemptRecord(n: attemptSeq, trigger: trigger, startedAtMs: now(), startedMono: mono(),
                                     endpointKind: endpointKind, endpointIndex: endpointIndex,
                                     endpointCount: endpointCount, predicted: verdicts))
        if journal.count > journalLimit { journal.removeFirst(journal.count - journalLimit) }
        journals[peer] = journal
        return attemptSeq
    }

    /// TCP connection established (transport only - not authentication, not traffic).
    func attemptTransport(_ peer: String, attempt: Int?) {
        guard let r = entry(peer, attempt), r.transportMono == nil else { return }
        r.transportMono = mono()
    }

    /// Adds route evidence without overwriting the result. An evidenced route is kept unless the new
    /// evidence comes from the established connection itself; "unknown"/"no_path" never replace it.
    func attemptRoute(_ peer: String, attempt: Int?, route: AttemptRoute) {
        guard let r = entry(peer, attempt), routeShouldReplace(r.route, route) else { return }
        r.route = route
        if r.result != nil { emit(peer, r, "route") }
    }

    func attemptAuthenticated(_ peer: String, attempt: Int?, session: String?) {
        guard let r = entry(peer, attempt) else { return }
        if r.authenticatedMono == nil { r.authenticatedMono = mono() }
        r.session = session
    }

    /// Another session of this peer won (duplicate or displaced).
    func attemptSuperseded(_ peer: String, attempt: Int?) {
        if let r = entry(peer, attempt) { finish(peer, r, "superseded") }
    }

    /// An authenticated session of this attempt ended; "active" stays if traffic was already seen.
    func attemptEnded(_ peer: String, attempt: Int?) {
        if let r = entry(peer, attempt) { finish(peer, r, r.authenticatedMono != nil ? "ended_without_traffic" : "ended") }
    }

    func attemptFailed(_ peer: String, reason: LinkReason, identityMismatch: Bool, attempt: Int? = nil) {
        let failureClass = retryFailureClass(reason, identityMismatch: identityMismatch)
        let a = actualFor(peer)
        a.failures += 1
        a.failuresByClass[failureClass, default: 0] += 1
        startIncident(a)
        apply(peer, .attemptFailed(failureClass))
        if let r = entry(peer, attempt) {
            if r.result == nil {
                r.failureClass = failureClass
                r.reason = reason
            }
            finish(peer, r, "failed")
        }
    }

    /// Authenticated session plus the first message after authentication.
    func active(_ peer: String, attempt: Int? = nil) {
        if let r = entry(peer, attempt) {
            if r.activeMono == nil { r.activeMono = mono() }
            finish(peer, r, "active")
        }
        let a = actualFor(peer)
        if let start = a.incidentStartMs {
            a.activeRecoveries += 1
            a.lastTimeToActiveMs = now() - start
            a.lastIncidentEvents = diagnosticsTotal() - a.incidentEventsAtStart
            a.lastIncidentWrites = writes.writes - a.incidentWritesAtStart
            a.incidentStartMs = nil
        }
        apply(peer, .active)
    }

    /// A significant event for every known peer.
    func event(_ trigger: RetryTrigger) {
        for peer in Set(actual.keys).union(predicted.keys) {
            actualFor(peer).significantEvents[trigger, default: 0] += 1
            apply(peer, .event(trigger))
        }
    }

    /// Discovery snapshot: a peer that appears or changes endpoints is a significant event for it.
    func presence(_ endpointsByPeer: [String: [String]]) {
        for (peer, endpoints) in endpointsByPeer {
            let signature = endpoints.sorted()
            if presence[peer] != signature {
                presence[peer] = signature
                actualFor(peer).significantEvents[.presence, default: 0] += 1
                apply(peer, .event(.presence))
            }
        }
        for peer in presence.keys where endpointsByPeer[peer] == nil { presence[peer] = nil }
    }

    func localFault() { localFaults += 1 }

    func forget(_ peer: String) {
        actual[peer] = nil
        journals[peer] = nil
        presence[peer] = nil
        predicted[peer] = nil
        for config in configs {
            do { try writes.count { try store.remove("\(config.name).\(peer)") } } catch { storeFailures += 1 }
        }
    }

    /// Export section: actual observations, predictions per candidate, comparison and estimates.
    func report() -> [String: Any] {
        var peers: [[String: Any]] = []
        for peer in Set(actual.keys).union(predicted.keys).sorted() {
            let a = actual[peer] ?? Actual()
            var candidates: [String: Any] = [:]
            for config in configs {
                let p = predicted[peer]?[config.name] ?? Predicted()
                var estimate: [String: Any] = [
                    "note": "estimate: today's per-attempt event/write volume scaled to the predicted attempts",
                    "attempts": p.allow,
                ]
                if let events = a.lastIncidentEvents, a.attempts > 0 { estimate["diagnosticEvents"] = events * Int64(p.allow) / Int64(a.attempts) }
                if let used = a.lastIncidentWrites, a.attempts > 0 { estimate["persistentWrites"] = used * Int64(p.allow) / Int64(a.attempts) }
                candidates[config.name] = [
                    "mode": p.state.mode.rawValue,
                    "consecutiveFailures": p.state.failures,
                    "wouldAllow": p.allow,
                    "wouldDefer": p.deny,
                    "deferredMs": p.deferredMs + openDeferredMs(p),
                    "transitions": Dictionary(uniqueKeysWithValues: p.transitions.map { ($0.key.rawValue, $0.value) }),
                    "comparison": ["attemptsAvoided": max(0, a.attempts - p.allow)],
                    "estimateIfEnforced": estimate,
                ] as [String: Any]
            }
            var actualJSON: [String: Any] = [
                "attempts": a.attempts,
                "attemptsByTrigger": Dictionary(uniqueKeysWithValues: a.attemptsByTrigger.map { ($0.key.token, $0.value) }),
                "failures": a.failures,
                "failuresByClass": Dictionary(uniqueKeysWithValues: a.failuresByClass.map { ($0.key.token, $0.value) }),
                "sessionsLost": a.sessionsLost,
                "activeRecoveries": a.activeRecoveries,
                "significantEvents": Dictionary(uniqueKeysWithValues: a.significantEvents.map { ($0.key.token, $0.value) }),
            ]
            if let since = a.incidentStartMs { actualJSON["openIncidentSince"] = since }
            if let value = a.lastTimeToActiveMs { actualJSON["lastTimeToActiveMs"] = value }
            if let value = a.lastIncidentEvents { actualJSON["lastIncidentDiagnosticEvents"] = value }
            if let value = a.lastIncidentWrites { actualJSON["lastIncidentPersistentWrites"] = value }
            peers.append(["peer": String(peer.prefix(8)), "actual": actualJSON, "predicted": candidates,
                          "recentAttempts": journalJSON(peer)])
        }
        return [
            "schema": 1,
            "mode": "shadow",
            "note": "predicted = what the candidate policy would have done; nothing predicted was executed",
            "candidates": configs.map(\.name),
            "peers": peers,
            "totals": [
                "diagnosticEventsRecorded": diagnosticsTotal(),
                "persistentWrites": writes.writes,
                "persistentWriteFailures": writes.failures,
                "shadowStoreFailures": storeFailures,
                "localFaults": localFaults,
            ] as [String: Any],
        ]
    }

    private func entry(_ peer: String, _ attempt: Int?) -> AttemptRecord? {
        guard let attempt else { return nil }
        return journals[peer]?.last { $0.n == attempt }
    }

    /// Sets the first final result only; later events never change it.
    private func finish(_ peer: String, _ r: AttemptRecord, _ result: String) {
        guard r.result == nil else { return }
        r.result = result
        r.endedMono = mono()
        r.endedAtMs = now()
        emit(peer, r, "finished")
    }

    private func emit(_ peer: String, _ r: AttemptRecord, _ event: String) {
        guard let onAttempt else { return }
        onAttempt(AttemptLogEntry(
            peer: peer, event: event, n: r.n, result: r.result ?? "pending", session: r.session,
            durationMs: (r.endedMono ?? mono()) - r.startedMono,
            // Route evidence that arrives after the result only adds the route.
            facts: event == "route" ? [
                "route": r.route?.type, "routeEvidence": r.route?.evidence, "resolvedEndpoint": r.route?.resolvedEndpoint,
            ] : [
                "trigger": r.trigger.rawValue,
                "endpointKind": r.endpointKind,
                "endpointIndex": r.endpointIndex,
                "endpointCount": r.endpointCount,
                "route": r.route?.type ?? "unknown",
                "routeEvidence": r.route?.evidence ?? "none",
                "resolvedEndpoint": r.route?.resolvedEndpoint,
                "transportMs": r.transportMono.map { $0 - r.startedMono },
                "authenticatedMs": r.authenticatedMono.map { $0 - r.startedMono },
                "activeMs": r.activeMono.map { $0 - r.startedMono },
                "failure": r.failureClass?.rawValue,
                "reason": r.reason?.token,
            ]
        ))
    }

    private func journalJSON(_ peer: String) -> [[String: Any]] {
        let nowMono = mono()
        return (journals[peer] ?? []).map { r in
            var endpoint: [String: Any] = ["kind": r.endpointKind]
            if let index = r.endpointIndex { endpoint["index"] = index }
            if let count = r.endpointCount { endpoint["count"] = count }
            var route: [String: Any] = ["type": r.route?.type ?? "unknown", "evidence": r.route?.evidence ?? "none"]
            if let resolved = r.route?.resolvedEndpoint { route["resolvedEndpoint"] = resolved }
            var stages: [String: Any] = [:]
            if let value = r.transportMono { stages["transportMs"] = value - r.startedMono }
            if let value = r.authenticatedMono { stages["authenticatedMs"] = value - r.startedMono }
            if let value = r.activeMono { stages["activeMs"] = value - r.startedMono }
            var predicted: [String: Any] = ["note": "what each candidate would have decided for this attempt; not executed"]
            for (name, verdict) in r.predicted {
                switch verdict {
                case .allow: predicted[name] = "allow"
                case .deny: predicted[name] = "defer"
                case .none: predicted[name] = "none"
                }
            }
            var value: [String: Any] = [
                "n": r.n,
                "kind": "actual",
                "trigger": r.trigger.token,
                "startedAt": r.startedAtMs,
                "endpoint": endpoint,
                // macOS has no network observation: available/default network are not known.
                "network": ["default": "unknown", "wifiAvailable": "unknown", "endpointOnWifiSubnet": "unknown"],
                "route": route,
                "stages": stages,
                "result": r.result ?? "pending",
                "durationMs": (r.endedMono ?? nowMono) - r.startedMono,
                "predicted": predicted,
            ]
            if r.result == nil { value["durationOpen"] = true }
            if let failure = r.failureClass { value["failure"] = failure.token }
            if let reason = r.reason { value["reason"] = reason.token }
            if let session = r.session { value["session"] = session }
            if let ended = r.endedAtMs { value["endedAt"] = ended }
            return value
        }
    }

    private func startIncident(_ a: Actual) {
        guard a.incidentStartMs == nil else { return }
        a.incidentStartMs = now()
        a.incidentEventsAtStart = diagnosticsTotal()
        a.incidentWritesAtStart = writes.writes
    }

    @discardableResult
    private func apply(_ peer: String, _ input: RetryInput) -> [String: ShadowVerdict] {
        let nowMs = now()
        var verdicts: [String: ShadowVerdict] = [:]
        for config in configs {
            let p = predictedFor(peer, config)
            let before = p.state
            let step = ShadowRetryPolicy.step(config, before, input, nowMs: nowMs, jitter: jitter())
            verdicts[config.name] = step.verdict
            switch step.verdict {
            case .allow: p.allow += 1
            case .deny: p.deny += 1
            case .none: break
            }
            if let transition = step.transition { p.transitions[transition, default: 0] += 1 }
            if step.state.mode != before.mode {
                if before.mode == .deferred, let since = p.modeSinceMs { p.deferredMs += nowMs - since }
                p.modeSinceMs = nowMs
                persist(peer, config, step.state)
            }
            p.state = step.state
            switch step.transition {
            case .deferred?, .blocked?:
                record("\(config.name)_\(step.transition!.rawValue)", step.state.lastClass?.token ?? "unknown", peer, step.state.failures)
            case .resumed?:
                if case let .event(trigger) = input {
                    record("\(config.name)_resumed", trigger.token, peer, step.state.failures)
                } else {
                    record("\(config.name)_resumed", "user", peer, step.state.failures)
                }
            case .reset?:
                if before.failures > 0 || before.mode != .idle { record("\(config.name)_reset", "active", peer, before.failures) }
            default:
                break
            }
        }
        return verdicts
    }

    private func persist(_ peer: String, _ config: RetryPolicyConfig, _ state: ShadowPeerState) {
        let key = "\(config.name).\(peer)"
        do {
            try writes.count {
                if state.mode == .idle {
                    try store.remove(key)
                } else {
                    try store.save(key, try JSONSerialization.data(withJSONObject: state.json()))
                }
            }
        } catch {
            storeFailures += 1
        }
    }

    private func openDeferredMs(_ p: Predicted) -> Int64 {
        guard p.state.mode == .deferred, let since = p.modeSinceMs else { return 0 }
        return now() - since
    }

    private func actualFor(_ peer: String) -> Actual {
        if let a = actual[peer] { return a }
        let a = Actual()
        actual[peer] = a
        return a
    }

    private func predictedFor(_ peer: String, _ config: RetryPolicyConfig) -> Predicted {
        if let p = predicted[peer]?[config.name] { return p }
        let p = Predicted()
        predicted[peer, default: [:]][config.name] = p
        return p
    }
}
