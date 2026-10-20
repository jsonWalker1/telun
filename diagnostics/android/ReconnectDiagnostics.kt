package dev.bridgey.android

// RECONNECT DIAGNOSTICS (Android): discovery presence of trusted peers and why a trusted peer is
// not dialled. Observation only - nothing here decides whether to dial; the reasons mirror
// ReconnectPlanner.discoveryDialTargets exactly (a null reason <=> the planner dials the peer).
// Endpoints are recorded as kinds and counts only, never addresses or hostnames.

/** Why the discovery planner does not dial [peerId] now; null when it does dial it. */
internal fun reconnectSkipReason(
    localDeviceId: String,
    peerId: String,
    trusted: Boolean,
    state: PeerConnectionState,
    /** Any session of the peer exists (identified or a pending dial) - PeerSessionManager.isBusy. */
    sessionBusy: Boolean,
    dialInFlight: Boolean,
    backoffPending: Boolean,
    presence: PeerPresence?,
): String? = when {
    !trusted -> "not_trusted"
    state == PeerConnectionState.CONNECTED -> "connected"
    sessionBusy -> "handshake_in_progress"
    dialInFlight -> "dial_in_flight"
    backoffPending -> "backoff_pending"
    presence == null -> "not_discovered"
    presence.endpoints.isEmpty() -> "no_endpoints"
    localDeviceId >= peerId -> "peer_dials" // only the lower deviceId dials from discovery
    else -> null
}

/**
 * Keeps the last skip reason per peer so a reason is recorded when it starts, not on every
 * discovery callback. A dial (null) or "connected" resets it silently; "connected" is never
 * recorded (the session events already say so).
 */
internal class ReconnectDecisionLog {
    private val last = mutableMapOf<String, String?>()

    /** The (peer, reason) pairs to record now. */
    @Synchronized fun changes(reasons: Map<String, String?>): List<Pair<String, String>> {
        val out = mutableListOf<Pair<String, String>>()
        reasons.forEach { (peer, reason) ->
            val previous = last[peer]
            last[peer] = reason
            if (reason != null && reason != "connected" && reason != previous) out += peer to reason
        }
        (last.keys - reasons.keys).toList().forEach(last::remove)
        return out
    }
}

/** One trusted peer's presence change. */
internal data class PresenceChange(val peer: String, val event: String, val endpointKinds: String, val endpointCount: Int)

/**
 * Presence of trusted peers only (other devices on the network are never recorded). A peer is
 * "found" when it appears, "lost" when it disappears, "endpoints_changed" when the kinds or the
 * number of its endpoints change.
 */
internal class PresenceTracker {
    private val known = mutableMapOf<String, Pair<String, Int>>()

    @Synchronized fun update(trusted: Set<String>, presence: Map<String, PeerPresence>): List<PresenceChange> {
        val now = presence.filterKeys { it in trusted }.mapValues { (_, p) ->
            p.endpoints.map { classifyEndpoint(it.host) }.distinct().sorted().joinToString("+").ifEmpty { "none" } to p.endpoints.size
        }
        val changes = mutableListOf<PresenceChange>()
        now.forEach { (peer, signature) ->
            val previous = known[peer]
            when {
                previous == null -> changes += PresenceChange(peer, "peer_found", signature.first, signature.second)
                previous != signature -> changes += PresenceChange(peer, "peer_endpoints_changed", signature.first, signature.second)
            }
        }
        (known.keys - now.keys).sorted().forEach { changes += PresenceChange(it, "peer_lost", "none", 0) }
        known.clear()
        known.putAll(now)
        return changes
    }
}

/** What the persistent log gets for discovery presence (see [PresenceDebouncer]). */
internal sealed class PresenceRecord {
    /** One change, recorded as it is. [delayedMs] > 0 when it was held back during a quiet period. */
    data class Change(val change: PresenceChange, val delayedMs: Long) : PresenceRecord()

    /** Several changes of one peer merged into one entry; [final] is the last observed change. */
    data class Flapping(
        val peer: String,
        val changes: Int,
        val found: Int,
        val lost: Int,
        val endpointsChanged: Int,
        /** From the first to the last merged change. */
        val spanMs: Long,
        val final: PresenceChange,
    ) : PresenceRecord()
}

/**
 * DIAGNOSTICS ONLY: keeps discovery flapping (a peer lost / found every few seconds) from rotating
 * the bounded persistent log. It sits between [PresenceTracker] and the log: discovery, presence,
 * reconnect and dial decisions never see it.
 *
 * Per peer: a change after [quietMs] without a recorded change is recorded at once (a real, stable
 * change is never delayed). Changes within [quietMs] of the last recorded one are held and written
 * as ONE entry once the peer has been quiet for [quietMs] - the change itself when it was a single
 * one, else a `peer_flapping` summary (count, span, final state). Continuous flapping writes a
 * summary at most every [maxWindowMs]. Nothing is dropped without being counted.
 */
internal class PresenceDebouncer(val quietMs: Long = 30_000, val maxWindowMs: Long = 300_000) {
    private class Pending(val firstMs: Long, var lastMs: Long, val changes: MutableList<PresenceChange>)

    private val lastRecordedMs = mutableMapOf<String, Long>()
    private val pending = sortedMapOf<String, Pending>()

    @Synchronized fun offer(changes: List<PresenceChange>, nowMs: Long): List<PresenceRecord> {
        // Held entries already due are written first (a late timer must not merge a new change into them).
        val out = flushDue(nowMs).toMutableList()
        changes.forEach { change ->
            val held = pending[change.peer]
            val last = lastRecordedMs[change.peer]
            when {
                held != null -> { held.lastMs = nowMs; held.changes += change }
                last != null && nowMs - last < quietMs -> pending[change.peer] = Pending(nowMs, nowMs, mutableListOf(change))
                else -> { lastRecordedMs[change.peer] = nowMs; out += PresenceRecord.Change(change, 0) }
            }
        }
        return out + flushDue(nowMs)
    }

    /** Held changes whose peer has been quiet long enough (or whose window is full). */
    @Synchronized fun flushDue(nowMs: Long): List<PresenceRecord> =
        flush(nowMs) { nowMs - it.lastMs >= quietMs || nowMs - it.firstMs >= maxWindowMs }

    /** Everything held (app pause/stop): written now, nothing is lost silently. */
    @Synchronized fun flushAll(nowMs: Long): List<PresenceRecord> = flush(nowMs) { true }

    /** When the next held entry is due; null when nothing is held. */
    @Synchronized fun nextFlushDelayMs(nowMs: Long): Long? =
        pending.values.minOfOrNull { maxOf(0, minOf(it.lastMs + quietMs, it.firstMs + maxWindowMs) - nowMs) }

    private fun flush(nowMs: Long, due: (Pending) -> Boolean): List<PresenceRecord> {
        val out = mutableListOf<PresenceRecord>()
        pending.entries.filter { due(it.value) }.forEach { (peer, held) ->
            pending.remove(peer)
            lastRecordedMs[peer] = held.lastMs // the entry describes the peer as of its last change
            out += if (held.changes.size == 1) {
                PresenceRecord.Change(held.changes.single(), nowMs - held.firstMs)
            } else {
                PresenceRecord.Flapping(
                    peer = peer,
                    changes = held.changes.size,
                    found = held.changes.count { it.event == "peer_found" },
                    lost = held.changes.count { it.event == "peer_lost" },
                    endpointsChanged = held.changes.count { it.event == "peer_endpoints_changed" },
                    spanMs = held.lastMs - held.firstMs,
                    final = held.changes.last(),
                )
            }
        }
        return out
    }
}

/**
 * DIAGNOSTICS ONLY: keeps the per-attempt events of a peer that stays unreachable (a sleeping Mac
 * dialled again and again) from pushing real history out of the bounded log. Connection behaviour
 * never sees it: it only decides which already-produced events are written.
 *
 * Per peer, since its last success (session authenticated / link recovered): the first
 * [detailedAttempts] attempt cycles (counted at `connect/attempt_started`) are written in full;
 * after that the per-attempt events are counted, not written, and one `diagnostics/attempts_suppressed`
 * summary is written at least every [summaryEveryMs] and when the peer connects again. Events that
 * are not per-attempt noise (outages, sessions, heartbeat, discovery...) are always written.
 */
internal class AttemptNoiseFilter(val detailedAttempts: Int = 3, val summaryEveryMs: Long = 600_000) {
    data class Summary(
        val peer: String,
        val attempts: Int,
        val suppressed: Int,
        val spanMs: Long,
        /** The most frequent suppressed events ("category_event" -> count), at most 6. */
        val counts: Map<String, Int>,
        val reason: String,
    )

    class Decision(val write: Boolean, val summaries: List<Summary>)

    private class PeerState {
        var attempts = 0
        var suppressedAttempts = 0
        var suppressed = 0
        val counts = mutableMapOf<String, Int>()
        var windowStartMs: Long? = null
    }

    private val peers = mutableMapOf<String, PeerState>()

    @Synchronized fun offer(category: String, event: String, peer: String?, nowMs: Long): Decision {
        if (peer == null) return Decision(true, emptyList())
        val key = "$category/$event"
        if (key in SUCCESSES) {
            val summary = flush(peer, nowMs, "connected")
            peers.remove(peer)
            return Decision(true, listOfNotNull(summary))
        }
        if (key !in NOISY) return Decision(true, emptyList())
        val state = peers.getOrPut(peer, ::PeerState)
        if (key == "connect/attempt_started") state.attempts++
        if (state.attempts <= detailedAttempts) return Decision(true, emptyList())
        val summaries = mutableListOf<Summary>()
        val start = state.windowStartMs
        if (start != null && nowMs - start >= summaryEveryMs) flush(peer, nowMs, "periodic")?.let(summaries::add)
        if (state.windowStartMs == null) state.windowStartMs = nowMs
        if (key == "connect/attempt_started") state.suppressedAttempts++
        state.suppressed++
        state.counts.merge("${category}_$event", 1, Int::plus)
        return Decision(false, summaries)
    }

    /** App stop / pause: a summary for every peer with suppressed events. */
    @Synchronized fun flushAll(nowMs: Long): List<Summary> = peers.keys.sorted().mapNotNull { flush(it, nowMs, "stopped") }

    private fun flush(peer: String, nowMs: Long, reason: String): Summary? {
        val state = peers[peer] ?: return null
        val start = state.windowStartMs ?: return null
        if (state.suppressed == 0) return null
        val top = state.counts.entries.sortedWith(compareByDescending<Map.Entry<String, Int>> { it.value }.thenBy { it.key })
            .take(6).associate { it.key to it.value }
        val summary = Summary(peer, state.suppressedAttempts, state.suppressed, nowMs - start, top, reason)
        state.suppressed = 0
        state.suppressedAttempts = 0
        state.counts.clear()
        state.windowStartMs = null
        return summary
    }

    companion object {
        val NOISY = setOf(
            "connect/attempt_started", "connect/timeout", "connect/tcp_failed", "attempt/finished", "attempt/route",
            "reconnect/scheduled", "reconnect/attempt", "reconnect/skipped", "session/ended_before_auth", "link/connect_failed",
        )
        val SUCCESSES = setOf("session/authenticated", "link/recovered")
    }
}
