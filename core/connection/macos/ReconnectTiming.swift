import Foundation

/// How long to wait before dial number `attempt` (0-based): 1, 2, 4, 8, 16 s, then 30 s at most.
func reconnectDelay(attempt: Int) -> TimeInterval {
    min(pow(2.0, Double(min(max(attempt, 0), 30))), 30)
}

/// Whether a session has been silent for too long. A peer that answered a heartbeat is late after `timeout`; one that never did
/// gets `fallbackTimeout` (audit C-09, as on Android): a session that went dark before its first heartbeat round trip used to
/// never expire on the Mac, and its CONNECTED slot refused every later connection until TCP itself gave up.
func heartbeatExpired(supported: Bool, lastReceivedAt: Date, now: Date = Date(), timeout: TimeInterval = 30,
                      fallbackTimeout: TimeInterval = 90) -> Bool {
    now.timeIntervalSince(lastReceivedAt) >= (supported ? timeout : fallbackTimeout)
}

/// Whether an ended TLS session is retried by the per-device backoff. A heartbeat timeout is our own close of a session that went
/// silent (hardware 2026-12-25: three of them, each left the phone on Bluetooth only for 3 to 10 minutes, because a local close is
/// "neutral"), so it is retried like a lost connection. So is a session that did not answer after a wake or a network change
/// (`networkLost`, audit C-07).
func shouldRetryEndedSession(end: TlsAttemptEnd, closeReason: LinkReason?) -> Bool {
    end.failureClass == .transient || closeReason == .heartbeat || closeReason == .networkLost
}

/// Audit C-06: per device, the endpoints ("host:port") discovery reports now that it did not report before. A device that
/// shows up at a new address is dialled there at once, not after the rest of a backoff aimed at its old one (up to ~31 s).
func newlyDiscoveredEndpoints(previous: [String: Set<String>], current: [String: Set<String>]) -> [String: Set<String>] {
    var result: [String: Set<String>] = [:]
    for (id, endpoints) in current {
        let fresh = endpoints.subtracting(previous[id] ?? [])
        if !fresh.isEmpty { result[id] = fresh }
    }
    return result
}

/// Review S-1 of C-06: a newly discovered endpoint replaces a device's pending retry at most once in this window (an advert that
/// comes and goes, or a spoofed one, would otherwise dial at once on every discovery pass).
let newEndpointBypassWindow: TimeInterval = 30

func newEndpointBypassAllowed(lastBypassAt: Date?, now: Date, window: TimeInterval = newEndpointBypassWindow) -> Bool {
    lastBypassAt.map { now.timeIntervalSince($0) >= window } ?? true
}

/// Review L-1 of abandonDial: a dial to an old address is ended for a new one at most once in this window per device.
let abandonDialWindow: TimeInterval = 5

func abandonDialAllowed(lastAbandonAt: Date?, now: Date, window: TimeInterval = abandonDialWindow) -> Bool {
    lastAbandonAt.map { now.timeIntervalSince($0) >= window } ?? true
}

/// C-07: wake and network events this close together are handled as one (QA RR1, review S-2).
let connectivityChangeSettle: TimeInterval = 1

/// Audit C-07: after a wake or a network change a connected session must show a sign of life (any message: the phone answers
/// the ping at once) within this long, or it ends and is redialled. Short against the 30 s heartbeat, long against a slow link.
let sessionProbeTimeout: TimeInterval = 5

/// Nothing arrived since the probe was sent.
func sessionProbeFailed(askedAt: Date, lastReceivedAt: Date) -> Bool { lastReceivedAt < askedAt }

/// A dial that is not authenticated this long after it started is abandoned (TCP connectionTimeout covers only the connect, and a
/// handshake or tls.auth that never ends would hold the per-device dial for good: seen on hardware, 9 minutes and 2 minutes).
let dialDeadline: TimeInterval = 15

/// HOTSPOT (hardware 2026-12-25): Android does not advertise the service into the phone's own hotspot, so a Mac on that hotspot
/// never discovers the phone. The phone says where its hotspot is over the authenticated BLE link (`net.hotspot`). An announced
/// address joins the rotation only when this Mac is in its /24 itself: a Mac on another network never dials it, so it does not
/// show its ids to whatever answers there (security review 2026-12-25, F1). There it goes FIRST, before the discovered endpoints
/// (or the last one): on the hotspot the advert's hostname can name the phone's address on another network (hardware 2026-12-25:
/// 12 minutes of dials to it; then 15 s lost on it before the hotspot was tried).
func reconnectCandidates(discovered: [(host: String, port: Int)], last: (host: String, port: Int)?, announced: [String],
                         localIPv4: [String], port: Int) -> [(host: String, port: Int)] {
    var candidates: [(host: String, port: Int)] = announced
        .filter { address in localIPv4.contains { sameIPv4Subnet24($0, address) } }.map { (host: $0, port: port) }
    for endpoint in discovered.isEmpty ? (last.map { [$0] } ?? []) : discovered where !candidates.contains(where: { $0.host == endpoint.host }) {
        candidates.append(endpoint)
    }
    return candidates
}

/// Android's hotspot is a /24; two addresses in the same /24 (an address equal to ours is not a peer).
func sameIPv4Subnet24(_ a: String, _ b: String) -> Bool {
    guard let x = ipv4Octets(a), let y = ipv4Octets(b) else { return false }
    return x.prefix(3) == y.prefix(3) && x[3] != y[3]
}

/// The addresses of `net.hotspot` (`{"addresses":[…]}`): at most 4 private IPv4 addresses in canonical dotted-quad form, the only
/// form that passes `ipv4Octets`, so what is dialled is exactly what was checked; anything else is dropped. nil: not valid.
func parseHotspotAnnouncement(_ data: Data) -> [String]? {
    guard data.count <= 512, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let list = json["addresses"] as? [String], list.count <= 4 else { return nil }
    return list.filter(isPrivateIPv4)
}

func isPrivateIPv4(_ address: String) -> Bool {
    guard let octets = ipv4Octets(address) else { return false }
    return octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1])) || (octets[0] == 192 && octets[1] == 168)
}

/// Strict dotted quad: four decimal octets of 1 to 3 ASCII digits, no sign, no leading zero, at most 255 (review S-1: "+10.0.0.5"
/// or "010.0.0.5" passed `UInt8(_:)`, and a resolver may read the leading zero as octal or the whole text as a host name).
func ipv4Octets(_ address: String) -> [UInt8]? {
    let parts = address.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4 else { return nil }
    var octets: [UInt8] = []
    for part in parts {
        guard (1...3).contains(part.count), part.allSatisfy({ $0.isASCII && $0.isNumber }), part.count == 1 || part.first != "0",
              let value = UInt8(part) else { return nil }
        octets.append(value)
    }
    return octets
}

/// HOTSPOT: what one ended dial means for the retry. A refusal at an announced address proves nothing about the phone (anything may
/// answer there): it is not counted as "forgotten there" (review F2) and the rotation goes on; after `hotspotRefusalLimit`
/// permanent ones the address is dropped (S-4), and the retry still goes on to the remaining endpoints (re-review: it used to stop
/// there and wait for discovery or the link).
struct HotspotAttemptVerdict: Equatable {
    let countAsRefused: Bool
    let refusals: Int
    let dropHotspot: Bool
    let retry: Bool
}

func hotspotAttemptVerdict(fromHotspot: Bool, authenticationFailed: Bool, failureClass: TlsFailureClass,
                           refusalsBefore: Int) -> HotspotAttemptVerdict {
    let refusals = fromHotspot && failureClass == .permanent ? refusalsBefore + 1 : refusalsBefore
    return HotspotAttemptVerdict(countAsRefused: authenticationFailed && !fromHotspot, refusals: refusals,
                                 dropHotspot: fromHotspot && refusals >= hotspotRefusalLimit,
                                 retry: failureClass == .transient || fromHotspot)
}

/// HOTSPOT (review S-3): an announcement outlives the phone's link this long; after that it is dropped (the phone resends it on a
/// new link), so a missed "off" does not leave an old subnet in the rotation for the whole run.
let hotspotLinkGrace: TimeInterval = 600

/// HOTSPOT (review S-4): permanent refusals at an announced address before it is dropped until the phone announces again.
let hotspotRefusalLimit = 3

/// ENDPOINT REFRESH: a dial of ours that never reached the peer (no route, timeout, refused, deadline) and will be retried asks
/// discovery to resolve the service it dialled again (its advertised host may have changed). The service whose host was dialled;
/// nil for any other end, an address no service advertises (the last endpoint, a hotspot) or no retry.
/// Audit 2026-12-26 C-01: this was decided in `endSession` on a session that was never ready, but since TLS step 5 a failed dial
/// never becomes a session, so the refresh never ran. It is now decided from the dial's own end.
func serviceToRefresh(after end: TlsAttemptEnd, willRetry: Bool, dialledHost: String?,
                      endpoints: [(host: String, serviceName: String)]) -> String? {
    guard willRetry, end.end == .transportFailed || end.end == .peerClosed, let dialledHost else { return nil }
    return endpoints.first { $0.host == dialledHost }?.serviceName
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
