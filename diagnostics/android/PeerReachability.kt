package dev.bridgey.android

import org.json.JSONObject

// P2 PEER REACHABILITY (read-only): one view of a peer across its transports - the TCP session,
// the BLE link, discovery presence and the freshness of feature state that can be PROVEN. It only
// aggregates state that already exists (PeerSessionManager, LinkOutageTracker, DeviceRegistry
// presence, BlePeripheral); it never sends anything, never decides routing or recovery and never
// infers a state it has no evidence for. Input for diagnostics and a future Health Engine.
// Mirrors macos PeerReachability.swift.
//
// Observed vs last known vs unknown:
//   - tcp.state, ble, presence, authenticatedPath: observed now.
//   - tcp lastDisconnect / openOutage: the last known event.
//   - reachable is only ever "reachable" (an authenticated path exists now) or "unknown": no link is
//     NOT proof that the device is unreachable.
// Feature freshness on Android: only "features" (the peer's features.update arrived). The phone is
// the source of notifications and Media Continuity state; the protocol has no confirmation from the
// Mac that it applied them, so they are not reported here (not even as "unknown").

/** What BlePeripheral exposes for reading (any thread). Times are elapsedRealtime. */
internal data class BleLinkStatus(val session: String, val authenticatedAtMs: Long, val lastReceivedMs: Long)

internal data class BleStatus(
    /** The BLE transport runs (flag on and started). */
    val running: Boolean,
    /** The GATT server is up (Bluetooth usable, permissions granted). */
    val serving: Boolean,
    val links: Map<String, BleLinkStatus>,
)

internal enum class LinkLiveness(val token: String) { CURRENT("current"), STALE("stale") }

internal enum class FeatureFreshness(val token: String) {
    /** The peer's state for this feature arrived on the current TCP session. */
    VERIFIED("verified"),
    /** A TCP session is up, but no evidence of that state arrived on it (not a fault by itself). */
    NOT_RECEIVED("not_received"),
    /** No current session. */
    UNKNOWN("unknown"),
}

internal enum class AuthenticatedPath(val token: String) { TCP("tcp"), BLE("ble"), BOTH("both"), NONE("none") }

internal data class TcpReachability(
    /** From PeerSessionManager: offline / connecting / verifying / connected. */
    val state: String,
    val liveness: LinkLiveness?,
    val lastReceivedAgeMs: Long?,
    /** Last known: why the previous session ended and when (LinkOutageTracker, wall clock). */
    val lastDisconnectReason: String?,
    val lastDisconnectAtMs: Long?,
    val openOutageSinceMs: Long?,
    val openOutageAttempts: Int?,
)

internal sealed class BleReachability(val token: String) {
    /** The BLE transport is off (the default flag) on this device. */
    object Disabled : BleReachability("disabled")
    /** Running, but the GATT server is not up (Bluetooth off, missing permission). */
    object Unavailable : BleReachability("unavailable")
    /** Running and serving, no authenticated link to this peer. */
    object NoLink : BleReachability("no_link")
    /** An authenticated link (key-confirmed) to this peer. */
    data class Authenticated(val session: String, val ageMs: Long, val lastReceivedAgeMs: Long, val liveness: LinkLiveness) :
        BleReachability("authenticated")
}

internal sealed class PresenceReachability {
    /** Advertised on the LAN (a hint, never proof of reachability). */
    data class Discovered(val endpointCount: Int, val endpointKinds: String) : PresenceReachability()
    object NotDiscovered : PresenceReachability()
}

internal data class PeerReachability(
    val deviceId: String,
    val tcp: TcpReachability,
    val ble: BleReachability,
    val presence: PresenceReachability,
    val features: Map<String, FeatureFreshness>,
    /** Routing context, informational only (never changed here): the attention Mac (Attention.kt). */
    val attention: Boolean,
    val active: Boolean,
) {
    val authenticatedPath: AuthenticatedPath
        get() {
            val tcpUp = tcp.state == "connected"
            val bleUp = ble is BleReachability.Authenticated
            return when {
                tcpUp && bleUp -> AuthenticatedPath.BOTH
                tcpUp -> AuthenticatedPath.TCP
                bleUp -> AuthenticatedPath.BLE
                else -> AuthenticatedPath.NONE
            }
        }

    /** "reachable" only when an authenticated path exists now; otherwise "unknown", never "unreachable". */
    val reachable: String get() = if (authenticatedPath == AuthenticatedPath.NONE) "unknown" else "reachable"

    fun toJson(): JSONObject = JSONObject()
        .put("peer", deviceId.take(8))
        .put("tcp", JSONObject().put("state", tcp.state).apply {
            tcp.liveness?.let { put("liveness", it.token) }
            tcp.lastReceivedAgeMs?.let { put("lastReceivedAgeMs", it) }
            tcp.lastDisconnectReason?.let { put("lastDisconnect", it) }
            tcp.lastDisconnectAtMs?.let { put("lastDisconnectAt", it) }
            tcp.openOutageSinceMs?.let { put("openOutageSince", it) }
            tcp.openOutageAttempts?.let { put("openOutageAttempts", it) }
        })
        .put("ble", JSONObject().put("state", ble.token).apply {
            if (ble is BleReachability.Authenticated) {
                put("session", ble.session).put("ageMs", ble.ageMs).put("lastReceivedAgeMs", ble.lastReceivedAgeMs).put("liveness", ble.liveness.token)
            }
        })
        .put("presence", when (presence) {
            is PresenceReachability.Discovered -> JSONObject().put("state", "discovered")
                .put("endpointCount", presence.endpointCount).put("endpointKinds", presence.endpointKinds)
            PresenceReachability.NotDiscovered -> JSONObject().put("state", "not_discovered")
        })
        .put("features", JSONObject().apply { features.forEach { (k, v) -> put(k, v.token) } })
        .put("authenticatedPath", authenticatedPath.token)
        .put("reachable", reachable)
        .put("attention", attention)
        .put("active", active)
}

internal object PeerReachabilityBuilder {
    /** The heartbeat timeout of a session that supports heartbeats (heartbeatExpired). */
    const val TCP_SILENCE_MS = 30_000L
    /** Without heartbeat support the session manager waits 90 s (heartbeatExpired's fallback). */
    const val TCP_SILENCE_FALLBACK_MS = 90_000L
    /** BlePeripheral.LINK_SILENCE_MS. */
    const val BLE_SILENCE_MS = 15_000L

    data class Inputs(
        val deviceId: String,
        val tcpState: PeerConnectionState,
        /** elapsedRealtime of the connected session's last frame. */
        val tcpLastReceivedMs: Long?,
        val tcpHeartbeatSupported: Boolean,
        val link: LinkOutageTracker.PeerLink?,
        /** null = the BLE transport does not exist (flag off). */
        val ble: BleStatus?,
        val presence: PeerPresence?,
        val capabilitiesReceived: Boolean,
        val attention: Boolean,
        val active: Boolean,
    )

    fun build(input: Inputs, nowMs: Long): PeerReachability {
        val connected = input.tcpState == PeerConnectionState.CONNECTED
        val tcpAge = if (connected) input.tcpLastReceivedMs?.let { nowMs - it } else null
        val tcpLimit = if (input.tcpHeartbeatSupported) TCP_SILENCE_MS else TCP_SILENCE_FALLBACK_MS
        val tcp = TcpReachability(
            state = input.tcpState.name.lowercase(),
            liveness = tcpAge?.let { if (it < tcpLimit) LinkLiveness.CURRENT else LinkLiveness.STALE },
            lastReceivedAgeMs = tcpAge,
            lastDisconnectReason = input.link?.lastDisconnect?.first?.token,
            lastDisconnectAtMs = input.link?.lastDisconnect?.second,
            openOutageSinceMs = input.link?.open?.startedAtMs,
            openOutageAttempts = input.link?.open?.attempts,
        )
        val bleStatus = input.ble
        val link = bleStatus?.links?.get(input.deviceId)
        val ble = when {
            bleStatus == null || !bleStatus.running -> BleReachability.Disabled
            link != null -> BleReachability.Authenticated(
                session = link.session,
                ageMs = nowMs - link.authenticatedAtMs,
                lastReceivedAgeMs = nowMs - link.lastReceivedMs,
                liveness = if (nowMs - link.lastReceivedMs < BLE_SILENCE_MS) LinkLiveness.CURRENT else LinkLiveness.STALE,
            )
            !bleStatus.serving -> BleReachability.Unavailable
            else -> BleReachability.NoLink
        }
        val presence = input.presence?.let { p ->
            PresenceReachability.Discovered(p.endpoints.size, p.endpoints.map { classifyEndpoint(it.host) }.distinct().sorted().joinToString("+").ifEmpty { "none" })
        } ?: PresenceReachability.NotDiscovered
        val features = mapOf(
            "features" to when {
                !connected -> FeatureFreshness.UNKNOWN
                input.capabilitiesReceived -> FeatureFreshness.VERIFIED
                else -> FeatureFreshness.NOT_RECEIVED
            },
        )
        return PeerReachability(input.deviceId, tcp, ble, presence, features, input.attention, input.active)
    }
}
