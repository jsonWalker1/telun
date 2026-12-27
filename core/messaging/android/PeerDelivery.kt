package dev.telun.android

// P4 DELIVERY CLASS: what a message requires of its transport, declared by the feature that sends it
// (a fixed property of the message or the call - never chosen at runtime by a Health Engine or by
// the transport). Mirrors macos PeerDelivery.swift. See docs/protocol.md "Delivery classes".
//
// P5 enables exactly the Media Continuity kinds (docs/protocol.md "Media Continuity over BLE"): their
// feature has defined idempotency (requestId, P1), size (no artwork over BLE when it does not fit),
// ordering (generation/sequence) and acknowledgement. Every other message goes over the peer's TCP
// session or is not sent at all.

enum class DeliveryClass {
    /** Only over the peer's authenticated TCP session (the default for every existing message). */
    SESSION_ONLY,
    /** A small, idempotent or versioned control message that a later phase MAY allow over a transport
     *  independent of the TCP session (BLE). Declares intent only. */
    SMALL_CONTROL,
}

internal enum class DeliveryRoute {
    /** The peer's connected TCP session. */
    SESSION,
    /** A session-independent transport (BLE link). Never returned while the kind is not enabled. */
    SESSION_INDEPENDENT,
    /** Not sent: the addressed peer has no usable route. Never another peer instead. */
    UNAVAILABLE,
}

/**
 * One peer's routes as the transport layer sees them right now (P4/P5). PairingCoordinator builds it in
 * one place (`transportState(to)`), so `send()` never reads the BLE link itself. Mirrors the Mac's
 * PeerTransportState: [sessionSuspect] = the session still exists here but the Mac already talks over
 * its BLE link (its side of the session is gone), so kinds the link carries skip that session.
 */
internal data class PeerTransportState(val linkReady: Boolean = false, val sessionSuspect: Boolean = false)

internal object PeerDelivery {
    /**
     * The single source of truth for which kinds may travel over the BLE link, per direction. A new
     * kind is its own explicit, reviewed step (BleWire accepted kinds derive from these).
     */
    val BLE_KINDS_MAC_TO_PHONE: Set<String> = setOf(
        "media.remote.action",
        // BLE CONTROL PLANE (BleControlPlane.kt): call actions only (the phone refuses any other action),
        // clipboard, battery, find. Both directions carry the same clipboard/battery/find kinds.
        "notifications.action",
        // D3 (HW 2026-11-17): a dismissal / Clear All on the target Mac reaches this phone over its link too.
        "notifications.dismiss", "notifications.dismissMany",
        "clipboard.update", "clipboard.rich", "clipboard.ack", "clipboard.rejected",
        "battery.update",
        // Telemetry of the shown peer (subscribe/unsubscribe, small state values); both ways.
        "telemetry.update", "telemetry.subscribe", "telemetry.unsubscribe",
        "find.start", "find.stop", "find.started", "find.stopped",
        // Phase 2 attention (A4): the Mac's own state and claims go this way only.
        "attention.report",
        // OD-29: a request to change automatic switching or to send alerts to this Mac; the phone confirms.
        "attention.setting",
        // Phone & Messages (Labs): an allowed Mac's requests and texts over its link (PhoneAppsProtocol.kt),
        // and its Phone window's calls (user 2026-11-25; the same checks as over the session).
        "phone.request", "sms.send", "calls.request",
        // PROD-36: the Mac's feature state over its link, so a link alone (no session yet, or settings
        // changed while only the link is up) knows what the Mac takes. Same payload as features.update.
        "features.link",
        // PROD-57: the connection mode, both ways.
        "link.mode",
    )
    val BLE_KINDS_PHONE_TO_MAC: Set<String> = setOf(
        "media.remote.state", "media.remote.action.ack",
        // BLE CONTROL PLANE: notification post/remove (incl. call posts) to the preferred Mac (NotificationBle.kt).
        "notifications.post", "notifications.remove",
        "clipboard.update", "clipboard.rich", "clipboard.ack", "clipboard.rejected",
        "battery.update",
        // Telemetry of the shown peer (subscribe/unsubscribe, small state values); both ways.
        "telemetry.update", "telemetry.subscribe", "telemetry.unsubscribe",
        "find.start", "find.stop", "find.started", "find.stopped",
        // Phase 2 attention (A4): the phone's answer (here, setting, a challenge) goes this way only.
        "attention.state",
        // Phone & Messages (Labs): one small page per request, change hints, the text's outcome.
        "phone.page", "phone.changed", "sms.sent",
        // The answer to a call request over the link (carries its requestId).
        "calls.started", "calls.confirmation_required", "calls.rejected",
        // PROD-36: this phone's feature state for the Mac over the link (as features.update).
        "features.link",
        // HOTSPOT: where this phone's own hotspot is (HotspotAnnounce.kt), phone to Mac only.
        "net.hotspot",
        // PROD-57: the connection mode, both ways.
        "link.mode",
    )

    /**
     * What this phone itself may send over a BLE link: only the Mac-bound direction. `send()` in
     * PairingCoordinator passes it, so a Mac-to-phone kind is never sent over BLE from here.
     */
    val BLE_SEND_KINDS: Set<String> = BLE_KINDS_PHONE_TO_MAC

    /** Message kinds a feature has explicitly enabled for a session-independent transport (P5: media only). */
    val ENABLED_SESSION_INDEPENDENT_KINDS: Set<String> = BLE_KINDS_MAC_TO_PHONE + BLE_KINDS_PHONE_TO_MAC

    /**
     * One route, for exactly one addressed peer. The session is used whenever it is connected (no
     * dual-send); a session-independent route only for an enabled SMALL_CONTROL kind while the
     * session is gone and that transport has an authenticated link to the same peer.
     */
    fun route(
        kind: String,
        deliveryClass: DeliveryClass,
        sessionConnected: Boolean,
        sessionIndependentLinkReady: Boolean,
        enabledKinds: Set<String> = ENABLED_SESSION_INDEPENDENT_KINDS,
    ): DeliveryRoute = when {
        sessionConnected -> DeliveryRoute.SESSION
        deliveryClass == DeliveryClass.SMALL_CONTROL && kind in enabledKinds && sessionIndependentLinkReady -> DeliveryRoute.SESSION_INDEPENDENT
        else -> DeliveryRoute.UNAVAILABLE
    }

    /**
     * The receive-side gate for the BLE link: a kind of the Mac-to-phone table, nothing else. The
     * TCP session keeps its own checks (session id, message id, decryption) - this does not replace them.
     */
    fun acceptsOverLink(kind: String): Boolean = kind in BLE_KINDS_MAC_TO_PHONE

    /**
     * Addressed delivery to exactly [deviceId]: its connected session, else (enabled SMALL_CONTROL kinds
     * only) its authenticated BLE link, else not sent. Never both, never another peer.
     */
    fun <S : Any> deliver(
        deviceId: String,
        kind: String,
        deliveryClass: DeliveryClass,
        peers: PeerSessionManager<S>,
        sessionIndependentLinkReady: Boolean,
        enabledKinds: Set<String> = ENABLED_SESSION_INDEPENDENT_KINDS,
        sessionUsable: Boolean = true,
        viaSessionIndependent: () -> Boolean = { false },
        viaSession: (S) -> Boolean,
    ): Boolean = when (route(kind, deliveryClass, peers.connectedSession(deviceId) != null && sessionUsable, sessionIndependentLinkReady, enabledKinds)) {
        DeliveryRoute.SESSION -> peers.deliver(deviceId, viaSession)
        DeliveryRoute.SESSION_INDEPENDENT -> viaSessionIndependent()
        DeliveryRoute.UNAVAILABLE -> false
    }

    /** [deliver] from the transport state: this side sends over the link only its own direction. */
    fun <S : Any> deliver(
        deviceId: String,
        kind: String,
        deliveryClass: DeliveryClass,
        peers: PeerSessionManager<S>,
        transport: PeerTransportState,
        enabledKinds: Set<String> = BLE_SEND_KINDS,
        viaSessionIndependent: () -> Boolean = { false },
        viaSession: (S) -> Boolean,
    ): Boolean = deliver(
        deviceId, kind, deliveryClass, peers, transport.linkReady, enabledKinds,
        sessionUsable(kind, deliveryClass, enabledKinds, transport.sessionSuspect), viaSessionIndependent, viaSession,
    )

    /** As on the Mac: only a smallControl kind the link may carry skips a suspect session; anything else
     *  has no other route and still tries the session. */
    fun sessionUsable(kind: String, deliveryClass: DeliveryClass, enabledKinds: Set<String>, sessionSuspect: Boolean): Boolean =
        !(sessionSuspect && deliveryClass == DeliveryClass.SMALL_CONTROL && kind in enabledKinds)
}
