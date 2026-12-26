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
