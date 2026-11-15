package dev.bridgey.android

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
 * PeerTransportState without its suspect-session flag (the phone keeps no such state).
 */
internal data class PeerTransportState(val linkReady: Boolean = false)

internal object PeerDelivery {
    /**
     * The single source of truth for which kinds may travel over the BLE link, per direction. A new
     * kind is its own explicit, reviewed step (BleWire accepted kinds derive from these).
     */
    val BLE_KINDS_MAC_TO_PHONE: Set<String> = setOf("media.remote.action")
    val BLE_KINDS_PHONE_TO_MAC: Set<String> = setOf("media.remote.state", "media.remote.action.ack")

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
        viaSessionIndependent: () -> Boolean = { false },
        viaSession: (S) -> Boolean,
    ): Boolean = when (route(kind, deliveryClass, peers.connectedSession(deviceId) != null, sessionIndependentLinkReady, enabledKinds)) {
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
        deviceId, kind, deliveryClass, peers, transport.linkReady, enabledKinds, viaSessionIndependent, viaSession
    )
}
