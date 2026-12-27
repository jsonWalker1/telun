import Foundation

// P4 DELIVERY CLASS: what a message requires of its transport, declared by the feature that sends it
// (a fixed property of the message or the call - never chosen at runtime by a Health Engine or by
// the transport). Mirrors android/.../PeerDelivery.kt. See docs/protocol.md "Delivery classes".
//
// P5 enables exactly the Media Continuity kinds (docs/protocol.md "Media Continuity over BLE"): their
// feature has defined idempotency (requestId, P1), size (no artwork over BLE when it does not fit),
// ordering (generation/sequence) and acknowledgement. Every other message goes over the peer's TCP
// session or is not sent at all.

enum DeliveryClass: Equatable {
    /// Only over the peer's authenticated TCP session (the default for every existing message).
    case sessionOnly
    /// A small, idempotent or versioned control message that a later phase MAY allow over a
    /// transport independent of the TCP session (BLE). Declares intent only.
    case smallControl
}

enum DeliveryRoute: Equatable {
    /// The peer's connected TCP session.
    case session
    /// A session-independent transport (BLE link). Never returned while the kind is not enabled.
    case sessionIndependent
    /// Not sent: the addressed peer has no usable route. Never another peer instead.
    case unavailable
}

/// One peer's routes as the transport layer sees them right now (P4/P5). Pairing builds it in one
/// place (`transportState(for:)`), so neither `send(to:)` nor a feature reads the BLE link or the
/// session's health directly. Whether a TCP session exists comes from the session table in `deliver`.
struct PeerTransportState: Equatable {
    /// The peer's TCP session still exists here but is suspected not to reach it: the peer already
    /// talks to this Mac over its BLE link (its side of the session is gone).
    var sessionSuspect = false
    /// An authenticated BLE link to the same peer is ready.
    var linkReady = false
}

enum PeerDelivery {
    /// The single source of truth for which kinds may travel over the BLE link, per direction. A new
    /// kind is its own explicit, reviewed step (BleWire's accepted kinds derive from these).
    static let bleKindsMacToPhone: Set<String> = [
        "media.remote.action",
        // BLE CONTROL PLANE (BleControlPlane.swift): call actions only (the phone refuses any other
        // action), clipboard, battery, find. Clipboard/battery/find kinds travel both ways.
        "notifications.action",
        // D3 (HW 2026-11-17): a dismissal / Clear All on this Mac reaches the phone over its link too.
        "notifications.dismiss", "notifications.dismissMany",
        "clipboard.update", "clipboard.rich", "clipboard.ack", "clipboard.rejected",
        "battery.update",
        // Telemetry of the shown peer (subscribe/unsubscribe, small state values); both ways.
        "telemetry.update", "telemetry.subscribe", "telemetry.unsubscribe",
        "find.start", "find.stop", "find.started", "find.stopped",
        // Phase 2 attention (A4): this Mac's own state and claims go this way only.
        "attention.report",
        // OD-29: a request to change automatic switching or to send alerts to this Mac; the phone confirms.
        "attention.setting",
        // Phone & Messages (Labs): requests and texts to a phone that allows this Mac, and the Phone
        // window's calls (user 2026-11-25; the phone checks them as over the session).
        "phone.request", "sms.send", "calls.request",
        // PROD-36: this Mac's feature state over the link (as features.update), so a link alone knows it.
        "features.link",
        // PROD-57: the connection mode, both ways.
        "link.mode",
    ]
    static let bleKindsPhoneToMac: Set<String> = [
        "media.remote.state", "media.remote.action.ack",
        // BLE CONTROL PLANE: notification post/remove (incl. call posts) from a phone whose preferred Mac this is.
        "notifications.post", "notifications.remove",
        "clipboard.update", "clipboard.rich", "clipboard.ack", "clipboard.rejected",
        "battery.update",
        // Telemetry of the shown peer (subscribe/unsubscribe, small state values); both ways.
        "telemetry.update", "telemetry.subscribe", "telemetry.unsubscribe",
        "find.start", "find.stop", "find.started", "find.stopped",
        // Phase 2 attention (A4): the phone's answer (here, setting, a challenge) comes this way only.
        "attention.state",
        // Phone & Messages (Labs): one small page per request, change hints, the text's outcome.
        "phone.page", "phone.changed", "sms.sent",
        // The answer to a call request over the link (carries its requestId).
        "calls.started", "calls.confirmation_required", "calls.rejected",
        // PROD-36: the phone's feature state over the link (as features.update).
        "features.link",
        // HOTSPOT: where the phone's own hotspot is (ReconnectTiming.swift reconnectCandidates), phone to Mac only.
        "net.hotspot",
        // PROD-57: the connection mode (both ways; the only kind besides net.hotspot a Disconnected link carries).
        "link.mode",
    ]

    /// What this Mac itself may send over a BLE link: only the phone-bound direction. `send(to:)` in
    /// Pairing passes it, so a phone-to-Mac kind is never sent over BLE from here (the phone drops it).
    static let bleSendKinds: Set<String> = bleKindsMacToPhone

    /// The receive-side gate for the BLE link: a kind of the phone-to-Mac table, nothing else. The
    /// TCP session has its own checks (session id, message id, decryption) - this does not replace them.
    static func acceptsOverLink(kind: String) -> Bool { bleKindsPhoneToMac.contains(kind) }

    /// Message kinds a feature has explicitly enabled for a session-independent transport (P5:
    /// Media Continuity only). `smallControl` on any other kind never leaves the TCP session.
    static let enabledSessionIndependentKinds: Set<String> = bleKindsMacToPhone.union(bleKindsPhoneToMac)

    /// Whether an existing session that is suspected not to reach the peer (P5: the peer already
    /// talks over its BLE link) is still chosen. Only a smallControl kind the link may carry skips it;
    /// anything else has no other route, so it still tries the session, as before.
    static func sessionUsable(kind: String, deliveryClass: DeliveryClass, enabledKinds: Set<String>,
                              sessionSuspect: Bool) -> Bool {
        !(sessionSuspect && deliveryClass == .smallControl && enabledKinds.contains(kind))
    }

    /// One route, for exactly one addressed peer. The session is used whenever it is connected (no
    /// dual-send); a session-independent route only for an enabled smallControl kind while the
    /// session is gone and that transport has an authenticated link to the same peer.
    static func route(
        kind: String,
        deliveryClass: DeliveryClass,
        sessionConnected: Bool,
        sessionIndependentLinkReady: Bool,
        enabledKinds: Set<String> = enabledSessionIndependentKinds
    ) -> DeliveryRoute {
        if sessionConnected { return .session }
        guard deliveryClass == .smallControl, enabledKinds.contains(kind), sessionIndependentLinkReady else { return .unavailable }
        return .sessionIndependent
    }

    /// Addressed delivery to exactly `deviceID`: its connected session, else (enabled smallControl
    /// kinds only) its authenticated BLE link, else not sent. Never both, never another peer.
    @discardableResult
    static func deliver<Session: AnyObject>(
        to deviceID: String,
        kind: String,
        deliveryClass: DeliveryClass,
        peers: PeerSessionManager<Session>,
        sessionIndependentLinkReady: Bool,
        enabledKinds: Set<String> = enabledSessionIndependentKinds,
        /// False when the session still exists here but is known not to reach the peer (P5: the peer
        /// already uses its BLE link) - the session is then not chosen; nothing is sent twice.
        sessionUsable: Bool = true,
        viaSessionIndependent: () -> Bool = { false },
        viaSession: (Session) -> Bool
    ) -> Bool {
        switch route(kind: kind, deliveryClass: deliveryClass,
                     sessionConnected: peers.connectedSession(for: deviceID) != nil && sessionUsable,
                     sessionIndependentLinkReady: sessionIndependentLinkReady, enabledKinds: enabledKinds) {
        case .session: return peers.deliver(to: deviceID, viaSession)
        case .sessionIndependent: return viaSessionIndependent()
        case .unavailable: return false
        }
    }

    /// `deliver` from the transport state: the suspect-session rule (`sessionUsable`) is applied here,
    /// in the transport layer, for exactly the kinds this side may send over the link.
    @discardableResult
    static func deliver<Session: AnyObject>(
        to deviceID: String,
        kind: String,
        deliveryClass: DeliveryClass,
        peers: PeerSessionManager<Session>,
        transport: PeerTransportState,
        enabledKinds: Set<String> = bleSendKinds,
        viaSessionIndependent: () -> Bool = { false },
        viaSession: (Session) -> Bool
    ) -> Bool {
        deliver(to: deviceID, kind: kind, deliveryClass: deliveryClass, peers: peers,
                sessionIndependentLinkReady: transport.linkReady, enabledKinds: enabledKinds,
                sessionUsable: sessionUsable(kind: kind, deliveryClass: deliveryClass, enabledKinds: enabledKinds,
                                             sessionSuspect: transport.sessionSuspect),
                viaSessionIndependent: viaSessionIndependent, viaSession: viaSession)
    }
}
