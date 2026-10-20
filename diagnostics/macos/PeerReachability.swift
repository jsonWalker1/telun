import Foundation

// P2 PEER REACHABILITY (read-only): one view of a peer across its transports - the TCP session,
// the BLE link, discovery presence and the freshness of feature state that can be PROVEN. It only
// aggregates state that already exists (PeerSessionManager, LinkOutageTracker, DeviceRegistry
// presence, BleCentral, Session.resyncVerified); it never sends anything, never decides routing or
// recovery and never infers a state it has no evidence for. Input for diagnostics and a future
// Health Engine. Mirrors android/.../PeerReachability.kt.
//
// Observed vs last known vs unknown:
//   - tcp.state, ble, presence, authenticatedPath: observed now.
//   - tcp.lastDisconnect / openOutage: the last known event.
//   - reachable is only ever `reachable` (an authenticated path exists now) or `unknown`: no link is
//     NOT proof that the device is unreachable.

/// A link is `current` while traffic arrived within the transport's own silence limit, else `stale`.
enum LinkLiveness: String, Equatable {
    case current
    case stale
}

struct TcpReachability: Equatable {
    /// From PeerSessionManager: offline / connecting / verifying / connected.
    let state: String
    let liveness: LinkLiveness?
    let lastReceivedAgeMs: Int64?
    /// Last known: why the previous session ended and when (LinkOutageTracker).
    let lastDisconnectReason: String?
    let lastDisconnectAtMs: Int64?
    /// An outage that is still open: since when and how many dials failed.
    let openOutageSinceMs: Int64?
    let openOutageAttempts: Int?
}

enum BleReachability: Equatable {
    /// The BLE transport is off (the default flag) on this device.
    case disabled
    /// Running, but this device's Bluetooth is not usable (off, not authorised).
    case unavailable
    /// Running, no authenticated link to this peer.
    case noLink
    /// An authenticated link (key-confirmed) to this peer.
    case authenticated(session: String, ageMs: Int64, lastReceivedAgeMs: Int64, liveness: LinkLiveness)
    /// The state could not be read.
    case unknown

    var token: String {
        switch self {
        case .disabled: return "disabled"
        case .unavailable: return "unavailable"
        case .noLink: return "no_link"
        case .authenticated: return "authenticated"
        case .unknown: return "unknown"
        }
    }
}

enum PresenceReachability: Equatable {
    /// Advertised on the LAN (a hint, never proof of reachability).
    case discovered(endpointCount: Int, endpointKinds: String)
    case notDiscovered
}

enum FeatureFreshness: String, Equatable {
    /// The peer's state for this feature arrived on the current TCP session (P5, media only: or
    /// was applied from its current BLE link while there is no session).
    case verified
    /// A TCP session is up, but no evidence of that state has arrived on it. Not a fault by
    /// itself: the peer may not send it to this device (e.g. it targets another Mac, MD-9/MD-10).
    case notReceived = "not_received"
    /// No current session, or this platform has no evidence it could use.
    case unknown
}

enum AuthenticatedPath: String, Equatable {
    case tcp, ble, both, none
}

struct PeerReachability: Equatable {
    let deviceID: String
    let tcp: TcpReachability
    let ble: BleReachability
    let presence: PresenceReachability
    /// Evidence-backed features only: "features" (its features.update arrived) for every peer;
    /// for an Android peer also "notifications" (a notifications.sync arrived) and "media" (a
    /// media.remote.state arrived).
    let features: [String: FeatureFreshness]
    /// Routing context, informational only (never changed here).
    let preferred: Bool
    let active: Bool

    var authenticatedPath: AuthenticatedPath {
        let tcpUp = tcp.state == "connected"
        let bleUp: Bool
        if case .authenticated = ble { bleUp = true } else { bleUp = false }
        switch (tcpUp, bleUp) {
        case (true, true): return .both
        case (true, false): return .tcp
        case (false, true): return .ble
        case (false, false): return .none
        }
    }

    /// `reachable` only when an authenticated path exists now; otherwise unknown, never "unreachable".
    var reachable: String { authenticatedPath == .none ? "unknown" : "reachable" }

    func json() -> [String: Any] {
        var tcpJSON: [String: Any] = ["state": tcp.state]
        if let liveness = tcp.liveness { tcpJSON["liveness"] = liveness.rawValue }
        if let age = tcp.lastReceivedAgeMs { tcpJSON["lastReceivedAgeMs"] = age }
        if let reason = tcp.lastDisconnectReason { tcpJSON["lastDisconnect"] = reason }
        if let at = tcp.lastDisconnectAtMs { tcpJSON["lastDisconnectAt"] = at }
        if let since = tcp.openOutageSinceMs { tcpJSON["openOutageSince"] = since }
        if let attempts = tcp.openOutageAttempts { tcpJSON["openOutageAttempts"] = attempts }
        var bleJSON: [String: Any] = ["state": ble.token]
        if case let .authenticated(session, ageMs, lastReceivedAgeMs, liveness) = ble {
            bleJSON["session"] = session
            bleJSON["ageMs"] = ageMs
            bleJSON["lastReceivedAgeMs"] = lastReceivedAgeMs
            bleJSON["liveness"] = liveness.rawValue
        }
        let presenceJSON: [String: Any]
        switch presence {
        case let .discovered(count, kinds): presenceJSON = ["state": "discovered", "endpointCount": count, "endpointKinds": kinds]
        case .notDiscovered: presenceJSON = ["state": "not_discovered"]
        }
        return [
            "peer": String(deviceID.prefix(8)), "tcp": tcpJSON, "ble": bleJSON, "presence": presenceJSON,
            "features": features.mapValues(\.rawValue), "authenticatedPath": authenticatedPath.rawValue,
            "reachable": reachable, "preferred": preferred, "active": active,
        ]
    }
}

/// What BleCentral exposes for reading (any thread).
struct BleLinkStatus: Equatable {
    let session: String
    let authenticatedAt: Date
    let lastReceivedAt: Date
}

enum PeerReachabilityBuilder {
    static let tcpSilenceLimit: TimeInterval = 30 // heartbeatExpired's timeout
    static let bleSilenceLimit: TimeInterval = BleCentral.silenceLimit

    struct Inputs {
        let deviceID: String
        let tcpState: PeerConnectionState
        let tcpLastReceivedAt: Date?
        /// The macOS session manager expires only sessions that support heartbeats (heartbeatExpired).
        let tcpHeartbeatSupported: Bool
        let link: LinkOutageTracker.PeerLink?
        /// False = the BLE transport is not running on this Mac (flag off).
        let bleRunning: Bool
        /// nil = unknown (could not read); only meaningful while running.
        let bluetoothOn: Bool?
        let bleLink: BleLinkStatus?
        let presence: PeerPresence?
        let capabilitiesReceived: Bool
        /// Session.resyncVerified of the connected session.
        let resyncVerified: Set<String>
        /// P5: a media state was APPLIED from the peer over its current BLE link.
        var bleMediaVerified: Bool = false
        /// Only an Android peer sends notifications / Media Continuity state to a Mac.
        let peerIsAndroid: Bool
        let preferred: Bool
        let active: Bool
    }

    static func build(_ input: Inputs, now: Date) -> PeerReachability {
        let connected = input.tcpState == .connected
        func ageMs(_ date: Date) -> Int64 { Int64(now.timeIntervalSince(date) * 1000) }
        let tcpAge = connected ? input.tcpLastReceivedAt.map(ageMs) : nil
        let tcp = TcpReachability(
            state: String(describing: input.tcpState),
            // Without heartbeat support the Mac never expires a session: no limit to compare with.
            liveness: input.tcpHeartbeatSupported ? tcpAge.map { Double($0) / 1000 < tcpSilenceLimit ? .current : .stale } : nil,
            lastReceivedAgeMs: tcpAge,
            lastDisconnectReason: input.link?.lastDisconnect?.reason.token,
            lastDisconnectAtMs: input.link?.lastDisconnect?.atMs,
            openOutageSinceMs: input.link?.open?.startedAtMs,
            openOutageAttempts: input.link?.open?.attempts
        )
        let ble: BleReachability
        if !input.bleRunning {
            ble = .disabled
        } else if let link = input.bleLink {
            let silence = now.timeIntervalSince(link.lastReceivedAt)
            ble = .authenticated(session: link.session, ageMs: ageMs(link.authenticatedAt), lastReceivedAgeMs: ageMs(link.lastReceivedAt),
                                 liveness: silence < bleSilenceLimit ? .current : .stale)
        } else if input.bluetoothOn == false {
            ble = .unavailable
        } else if input.bluetoothOn == true {
            ble = .noLink
        } else {
            ble = .unknown
        }
        let presence: PresenceReachability = input.presence.map { item in
            let kinds = Set(item.endpoints.map { classifyEndpoint($0.host) }).sorted().joined(separator: "+")
            return .discovered(endpointCount: item.endpoints.count, endpointKinds: kinds.isEmpty ? "none" : kinds)
        } ?? .notDiscovered
        func freshness(_ verified: Bool) -> FeatureFreshness { connected ? (verified ? .verified : .notReceived) : .unknown }
        var features = ["features": freshness(input.capabilitiesReceived)]
        if input.peerIsAndroid {
            features["notifications"] = freshness(input.resyncVerified.contains("notifications"))
            // P5: without a session, a state applied over the current BLE link is evidence too.
            features["media"] = connected ? freshness(input.resyncVerified.contains("media"))
                : (input.bleMediaVerified ? .verified : .unknown)
        }
        return PeerReachability(
            deviceID: input.deviceID,
            tcp: tcp,
            ble: ble,
            presence: presence,
            features: features,
            preferred: input.preferred,
            active: input.active
        )
    }
}
