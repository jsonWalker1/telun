package dev.bridgey.android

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
 * Whether a `ConnectivityManager.onLost` should close the session now or is debounce noise: the same 3 s window as
 * `NsdDiscoveryService.restartNsd()`, because callbacks come in bursts. A pure function so it needs no ConnectivityManager.
 */
internal fun shouldActOnNetworkLoss(lastHandledElapsedMs: Long, nowMillis: Long, debounceMillis: Long = 3_000L): Boolean =
    nowMillis - lastHandledElapsedMs >= debounceMillis
