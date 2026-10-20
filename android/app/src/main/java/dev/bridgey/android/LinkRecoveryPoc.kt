package dev.bridgey.android

// POC-1: SELF-HEALING CONNECTION (proof of concept, NOT wired into the app)
//
// A pure OBSERVE -> CLASSIFY -> DECIDE step for one peer link, plus a single-flight gate for
// RECOVER. Nothing in the production Core calls this: it exists to prove the decision logic in
// unit tests and against real loopback sockets (LinkRecoveryTransportPocTest). Wiring it into
// PairingCoordinator would be a separate, approved step behind an explicit test mode.
//
// Inputs map to signals Bridgey has today, except where marked NEW:
//   phase                  - PeerSessionManager phase (CONNECTING / VERIFYING / CONNECTED)
//   lastReceivedAgeMs      - Session.lastReceivedAtMillis
//   heartbeatSupported     - Session.heartbeatSupported
//   networkAvailable       - ConnectivityManager default-network callbacks (onLost today)
//   endpointKnown          - DeviceRegistry.presence (discovery)
//   dialInFlight           - outgoingDials / reconnectJobs
//   failedAttempts         - LinkOutageTracker open outage attempts (Diagnostics V1)
//   msSinceLastAttempt     - LinkOutageTracker lastConnect time (Diagnostics V1)
//   probeOutstandingMs     - NEW: when an on-demand heartbeat.ping was sent without an answer yet
//   trafficSinceConnected  - NEW: whether any message arrived after the session became CONNECTED

internal enum class LinkPhase { NONE, CONNECTING, AUTHENTICATED }

internal enum class LinkHealth {
    /** Authenticated session with recent traffic. */
    HEALTHY,
    /** Authenticated session that went quiet longer than a heartbeat round trip. */
    SUSPECT,
    /** No usable session: the quiet session failed its probe, or there is no session at all. */
    DEAD,
    /** A dial or handshake is in flight, or a new session has not proven traffic yet. */
    RECOVERING,
    /** A new authenticated session that has carried traffic after it connected. */
    RECOVERED_VERIFIED,
    /** Recovery is not possible right now (no network, no endpoint, attempt budget used up). */
    BLOCKED,
}

internal enum class RecoveryAction { NONE, PROBE, CLOSE_STALE_SESSION, DIAL, WAIT_BACKOFF, WAIT_FOR_NETWORK, WAIT_FOR_DISCOVERY, GIVE_UP }

internal data class LinkObservation(
    val phase: LinkPhase,
    val lastReceivedAgeMs: Long? = null,
    val heartbeatSupported: Boolean = true,
    val probeOutstandingMs: Long? = null,
    val trafficSinceConnected: Boolean = false,
    /** True for a session created by a recovery (so its first traffic is a verified recovery). */
    val recovering: Boolean = false,
    val networkAvailable: Boolean = true,
    val endpointKnown: Boolean = true,
    val dialInFlight: Boolean = false,
    val failedAttempts: Int = 0,
    val msSinceLastAttempt: Long? = null,
)

internal data class LinkDecision(val health: LinkHealth, val action: RecoveryAction, val why: String)

internal data class LinkRecoveryPolicy(
    /** A session quiet this long is suspect (heartbeat interval 10 s, so one missed round trip). */
    val suspectAfterMs: Long = 15_000,
    /** An unanswered on-demand probe makes the session dead after this long. */
    val probeTimeoutMs: Long = 5_000,
    /** Never wait longer than the existing heartbeat timeouts (30 s / 90 s without heartbeat). */
    val deadAfterMs: Long = 30_000,
    val deadAfterWithoutHeartbeatMs: Long = 90_000,
    /** Bounded: after this many failed dials recovery stops until a new signal resets it. */
    val maxAttempts: Int = 8,
    val backoffMs: (Int) -> Long = ::reconnectDelayMillis,
) {
    fun decide(o: LinkObservation): LinkDecision = when (o.phase) {
        LinkPhase.AUTHENTICATED -> authenticated(o)
        LinkPhase.CONNECTING -> LinkDecision(LinkHealth.RECOVERING, RecoveryAction.NONE, "handshake in flight")
        LinkPhase.NONE -> disconnected(o)
    }

    private fun authenticated(o: LinkObservation): LinkDecision {
        val age = o.lastReceivedAgeMs ?: 0
        val deadAfter = if (o.heartbeatSupported) deadAfterMs else deadAfterWithoutHeartbeatMs
        val probe = o.probeOutstandingMs
        return when {
            // An open, authenticated socket is not yet proof: it has to carry traffic.
            !o.trafficSinceConnected ->
                if (age >= deadAfter) LinkDecision(LinkHealth.DEAD, RecoveryAction.CLOSE_STALE_SESSION, "no traffic since connect")
                else LinkDecision(LinkHealth.RECOVERING, RecoveryAction.NONE, "authenticated, waiting for first traffic")
            age < suspectAfterMs ->
                LinkDecision(if (o.recovering) LinkHealth.RECOVERED_VERIFIED else LinkHealth.HEALTHY, RecoveryAction.NONE, "recent traffic")
            age >= deadAfter -> LinkDecision(LinkHealth.DEAD, RecoveryAction.CLOSE_STALE_SESSION, "silent past the heartbeat timeout")
            probe == null -> LinkDecision(LinkHealth.SUSPECT, RecoveryAction.PROBE, "quiet; probing")
            probe >= probeTimeoutMs -> LinkDecision(LinkHealth.DEAD, RecoveryAction.CLOSE_STALE_SESSION, "probe unanswered")
            else -> LinkDecision(LinkHealth.SUSPECT, RecoveryAction.NONE, "probe outstanding")
        }
    }

    private fun disconnected(o: LinkObservation): LinkDecision = when {
        o.dialInFlight -> LinkDecision(LinkHealth.RECOVERING, RecoveryAction.NONE, "dial in flight")
        !o.networkAvailable -> LinkDecision(LinkHealth.BLOCKED, RecoveryAction.WAIT_FOR_NETWORK, "no network")
        // A discovered peer is only a candidate; without an endpoint there is nothing to dial.
        !o.endpointKnown -> LinkDecision(LinkHealth.BLOCKED, RecoveryAction.WAIT_FOR_DISCOVERY, "no endpoint")
        o.failedAttempts >= maxAttempts -> LinkDecision(LinkHealth.BLOCKED, RecoveryAction.GIVE_UP, "attempt budget used up")
        o.msSinceLastAttempt != null && o.failedAttempts > 0 && o.msSinceLastAttempt < backoffMs(o.failedAttempts - 1) ->
            LinkDecision(LinkHealth.DEAD, RecoveryAction.WAIT_BACKOFF, "backing off")
        else -> LinkDecision(LinkHealth.DEAD, RecoveryAction.DIAL, "no session")
    }
}

/** RECOVER is single-flight per peer: concurrent requests get no token and must not act. */
internal class RecoveryGate {
    private val inFlight = mutableSetOf<String>()

    @Synchronized fun tryBegin(deviceId: String): Boolean = inFlight.add(deviceId)

    @Synchronized fun finish(deviceId: String) { inFlight.remove(deviceId) }

    @Synchronized fun isRecovering(deviceId: String): Boolean = deviceId in inFlight
}
