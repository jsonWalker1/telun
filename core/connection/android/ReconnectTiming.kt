package dev.telun.android

/** How long to wait before dial number [attempt] (0-based): 1, 2, 4, 8, 16 s, then 30 s at most. */
internal fun reconnectDelayMillis(attempt: Int): Long =
    minOf(1L shl attempt.coerceIn(0, 30), 30L) * 1_000L

/**
 * Whether a session has been silent for too long. A peer that has shown it understands heartbeat.ping/pong
 * ([supported]) is declared dead after [timeoutMillis]: a missed heartbeat is a fast, reliable signal. One that never
 * did gets the longer [fallbackTimeoutMillis]; without it, an older peer, or a connection that goes dark before its
 * first heartbeat round trip, would never expire and the existing-session guard would reject every later reconnect.
 * [lastReceivedAtMillis] starts at the session's creation, so a new session is never expired at once.
 */
internal fun heartbeatExpired(
    supported: Boolean,
    lastReceivedAtMillis: Long,
    nowMillis: Long,
    timeoutMillis: Long = 30_000L,
    fallbackTimeoutMillis: Long = 90_000L,
): Boolean = nowMillis - lastReceivedAtMillis >= if (supported) timeoutMillis else fallbackTimeoutMillis

/**
 * Audit C-08: whether the loss of the default network ends a session. Only one whose local address belonged to that network
 * (a session over the phone's own hotspot or another LAN survives the loss of mobile data); when either address is unknown
 * the session is ended, as before.
 */
internal fun sessionRanOnLostNetwork(local: java.net.InetAddress?, lostAddresses: Set<java.net.InetAddress>?): Boolean =
    local == null || local.isAnyLocalAddress || lostAddresses == null || local in lostAddresses // wildcard: unknown (QA RR5)

/** Review S-1 of C-06: a newly discovered endpoint replaces a peer's pending retry at most once in this window. */
internal const val NEW_ENDPOINT_BYPASS_WINDOW_MILLIS = 30_000L

internal fun newEndpointBypassAllowed(lastBypassAtMillis: Long?, nowMillis: Long, windowMillis: Long = NEW_ENDPOINT_BYPASS_WINDOW_MILLIS): Boolean =
    lastBypassAtMillis == null || nowMillis - lastBypassAtMillis >= windowMillis

/** Audit C-16: a connected session younger than this that goes away keeps its backoff instead of an immediate redial. */
internal const val SHORT_SESSION_MILLIS = 30_000L

internal fun redialAtOnceAfterLoss(sessionAgeMillis: Long): Boolean = sessionAgeMillis >= SHORT_SESSION_MILLIS

/**
 * Audit C-06 (the twin of ReconnectTiming.swift): per device, the endpoints ("host:port") discovery reports now that it did not
 * report before. A peer at a new address replaces a pending retry, so it is dialled now, not after the rest of the backoff.
 */
internal fun newlyDiscoveredEndpoints(previous: Map<String, Set<String>>, current: Map<String, Set<String>>): Map<String, Set<String>> =
    current.mapValues { (id, endpoints) -> endpoints - previous[id].orEmpty() }.filterValues { it.isNotEmpty() }

/**
 * PEER_DIALS FALLBACK (audit C-05, the twin of ReconnectTiming.swift). Only the lower deviceId dials from discovery; when that
 * peer cannot reach or see us both sides wait. A trusted peer we discover and that does not connect within this grace gets ONE
 * dial from us. The grace is the longest step of the normal dialer's backoff plus 5 s for its resolve, so normally the lower-id
 * peer dials first.
 */
internal val PEER_DIALS_FALLBACK_GRACE_MILLIS: Long = reconnectDelayMillis(Int.MAX_VALUE) + 5_000L

/** At most one grace timer per peer; a repeated discovery pass never re-arms a pending one. */
internal class PeerDialsFallback(
    private val graceMillis: Long = PEER_DIALS_FALLBACK_GRACE_MILLIS,
    private val schedule: (Long, () -> Unit) -> Unit,
) {
    private val waiting = HashSet<String>()

    /** Starts a timer for each of [peers] not already waiting and returns those, sorted. [fire] runs once per timer and must look at the peer again. */
    fun arm(peers: Set<String>, fire: (String) -> Unit): List<String> {
        val fresh = synchronized(waiting) { (peers - waiting).sorted().also { waiting.addAll(it) } }
        fresh.forEach { peer ->
            schedule(graceMillis) {
                synchronized(waiting) { waiting.remove(peer) }
                fire(peer)
            }
        }
        return fresh
    }

    fun isPending(peer: String): Boolean = synchronized(waiting) { peer in waiting }
}

/**
 * HEARTBEAT WATCHDOG (audit 2026-12-26, C-02): decides a session's expiry on its own coroutine, every [intervalMillis] while
 * [alive], and calls [onExpired] once when [expired]. It used to be decided by the session's read loop, which also sends the
 * pings and handles messages: a TLS write has no timeout, so one write stuck on a dead link (a full send buffer) held the read
 * loop and the session looked connected until the kernel gave up on TCP (~15 min). Nothing here writes or takes a session lock.
 */
internal suspend fun watchSessionLiveness(
    intervalMillis: Long,
    alive: () -> Boolean,
    expired: () -> Boolean,
    confirmMillis: Long = 1_000L,
    onExpired: () -> Unit,
) {
    while (true) {
        kotlinx.coroutines.delay(intervalMillis)
        if (!alive()) return
        if (!expired()) continue
        // QA R2: right after the CPU resumes (Doze) this check can run before the reader has delivered what arrived meanwhile;
        // an expiry holds only if it still holds a moment later.
        kotlinx.coroutines.delay(confirmMillis)
        if (alive() && expired()) return onExpired()
    }
}

/**
 * Whether a `ConnectivityManager.onLost` should close the session now or is debounce noise: the same 3 s window as
 * `NsdDiscoveryService.restartNsd()`, because callbacks come in bursts. A pure function so it needs no ConnectivityManager.
 */
internal fun shouldActOnNetworkLoss(lastHandledElapsedMs: Long, nowMillis: Long, debounceMillis: Long = 3_000L): Boolean =
    nowMillis - lastHandledElapsedMs >= debounceMillis
