import Foundation

/// How long to wait before dial number `attempt` (0-based): 1, 2, 4, 8, 16 s, then 30 s at most.
func reconnectDelay(attempt: Int) -> TimeInterval {
    min(pow(2.0, Double(min(max(attempt, 0), 30))), 30)
}

/// Whether a session has been silent for too long. Only a peer that agreed to heartbeats can be late with one.
func heartbeatExpired(supported: Bool, lastReceivedAt: Date, now: Date = Date(), timeout: TimeInterval = 30) -> Bool {
    supported && now.timeIntervalSince(lastReceivedAt) >= timeout
}

/// Whether an ended TLS session is retried by the per-device backoff. A heartbeat timeout is our own close of a session that went
/// silent (hardware 2026-12-25: three of them, each left the phone on Bluetooth only for 3 to 10 minutes, because a local close is
/// "neutral"), so it is retried like a lost connection.
func shouldRetryEndedSession(end: TlsAttemptEnd, closeReason: LinkReason?) -> Bool {
    end.failureClass == .transient || closeReason == .heartbeat
}

/// A dial that is not authenticated this long after it started is abandoned (TCP connectionTimeout covers only the connect, and a
/// handshake or tls.auth that never ends would hold the per-device dial for good: seen on hardware, 9 minutes and 2 minutes).
let dialDeadline: TimeInterval = 15

/// HOTSPOT (hardware 2026-12-25): a phone that shares its connection is this Mac's gateway, and Android does not advertise the
/// service into its own hotspot, so discovery never sees it there. With no discovered endpoint, retries also try the network's
/// gateways on the Telun port; TLS and tls.auth admit only the paired phone, so any other gateway just refuses one connection.
func reconnectCandidates(discovered: [(host: String, port: Int)], last: (host: String, port: Int)?, gateways: [String],
                         port: Int) -> [(host: String, port: Int)] {
    if !discovered.isEmpty { return discovered }
    var candidates: [(host: String, port: Int)] = last.map { [$0] } ?? []
    for gateway in gateways where !candidates.contains(where: { $0.host == gateway }) { candidates.append((gateway, port)) }
    return candidates
}

/// ENDPOINT REFRESH: a dial of ours that ended before TCP connected, and will be retried, asks discovery to resolve the
/// peer's service again (its advertised host may have changed).
func shouldRefreshEndpoint(scheduleReconnect: Bool, initiatedLocally: Bool, transportReady: Bool) -> Bool {
    scheduleReconnect && initiatedLocally && !transportReady
}

/// PEER_DIALS FALLBACK. Only the lower deviceId dials from discovery (`ReconnectPlanner`). When that peer cannot see us
/// (observed: an Android phone missed a restarted Mac's advert for 7m43s) both sides wait forever. A trusted peer we
/// discover and that does not connect within this grace gets ONE dial from us; a failure then continues through the
/// existing per-device backoff. The grace is the longest delay the normal dialer's own backoff can take (the 30 s cap
/// of `reconnectDelay`) plus 5 s for its discovery resolve, so in ordinary conditions the lower-id peer dials first.
let peerDialsFallbackGrace: TimeInterval = reconnectDelay(attempt: .max) + 5

/// Arms at most one grace timer per peer; a repeated discovery pass never re-arms a pending one.
final class PeerDialsFallback {
    typealias Schedule = (TimeInterval, @escaping () -> Void) -> Void

    private var waiting: Set<String> = []
    private let grace: TimeInterval
    private let schedule: Schedule

    init(grace: TimeInterval = peerDialsFallbackGrace,
         schedule: @escaping Schedule = { delay, work in DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work) }) {
        self.grace = grace
        self.schedule = schedule
    }

    /// Starts a timer for each of `peers` that is not already waiting and returns those, sorted. `fire` runs once per
    /// timer and must look at the peer again: it may have connected meanwhile.
    @discardableResult
    func arm(_ peers: Set<String>, fire: @escaping (String) -> Void) -> [String] {
        let fresh = peers.subtracting(waiting).sorted()
        for peer in fresh {
            waiting.insert(peer)
            schedule(grace) { [weak self] in
                self?.waiting.remove(peer)
                fire(peer)
            }
        }
        return fresh
    }

    func isPending(_ peer: String) -> Bool { waiting.contains(peer) }
}
