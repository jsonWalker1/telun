package dev.bridgey.android

// MULTI-MAC ATTENTION, PHASE 1 (implicit attention; plan: multi-mac-attention.md)
//
// Phone alerts - notifications, incoming calls and Now Playing - go to one Mac at a time: the
// attention Mac. Notifications, calls and media read this one target; none of them chooses its own.
// Phase 1 infers the attention Mac from what the phone already knows, with no message of its own:
//
//   - With no attention Mac, the best reachable candidate takes it: a Mac with a TCP session before
//     one reachable only over its BLE link (the session says the Mac is awake), then the earliest
//     connected.
//   - An authenticated user action from a Mac (clipboard sent to this phone, Find, Ping) is an
//     implicit claim: that Mac takes attention.
//   - The attention Mac keeps it while it is reachable over TCP or BLE. Losing only TCP changes
//     nothing; losing both keeps it for [AttentionTracker.LOSS_GRACE_MS], then the best other Mac
//     takes over.
//   - A reconnect, a wake or a new session never claims: a Mac that comes back stays where it is
//     until the user does something on it.
//
// Attention is routing for phone alerts only. It never grants anything: trust, grants, direct calls
// (AS_SET) and the legacy single-peer features (activePeer) do not depend on it.

/**
 * One Mac that may hold attention: trusted, phone alerts allowed for it (local grant and its
 * capability), with its current routes. [order] is its TCP connection order (earlier first);
 * Int.MAX_VALUE without a session.
 */
internal data class AttentionCandidate(
    val deviceId: String,
    val tcp: Boolean,
    val ble: Boolean,
    val order: Int = Int.MAX_VALUE,
) {
    val reachable: Boolean get() = tcp || ble
}

/**
 * One trusted Mac as a candidate, or null. [sessionOrder]: its TCP connection order, null without a
 * session. [sessionOffers]: whether its session takes phone alerts (local grant and its capability);
 * null without a session or while that session's features.update has not arrived yet - a session
 * that just started (a reconnect) must not drop its Mac, so it is judged like a Mac without one, by
 * [lastSessionOffers] (its last session's capabilities, persisted, and today's grant).
 */
internal fun attentionCandidate(
    deviceId: String,
    sessionOrder: Int?,
    sessionOffers: Boolean?,
    lastSessionOffers: Boolean,
    ble: Boolean,
): AttentionCandidate? = when (sessionOffers ?: lastSessionOffers) {
    false -> null
    true -> AttentionCandidate(deviceId, tcp = sessionOrder != null, ble = ble, order = sessionOrder ?: Int.MAX_VALUE)
}

/**
 * The committed attention Mac and how it changes. Pure (time is passed in) and thread-safe.
 * Anti ping-pong (security review 2026-11-30, A2): a claim from another Mac is refused while the
 * attention Mac itself claimed within [holderQuietMs], and one Mac takes attention by claims at most
 * [claimSwitchesPerWindow] times per [claimWindowMs].
 */
internal class AttentionTracker(
    private val graceMs: Long = LOSS_GRACE_MS,
    private val holderQuietMs: Long = HOLDER_QUIET_MS,
    private val claimWindowMs: Long = CLAIM_WINDOW_MS,
    private val claimSwitchesPerWindow: Int = CLAIM_SWITCHES_PER_WINDOW,
) {
    /** [recheckAtMs]: when the evaluation must run again because a grace period ends. */
    data class Step(val target: String?, val changed: Boolean, val recheckAtMs: Long?)

    @Volatile var target: String? = null
        private set
    private var lostAtMs: Long? = null
    private val lastClaimMs = mutableMapOf<String, Long>()
    private val claimSwitches = mutableMapOf<String, MutableList<Long>>()

    /** [candidates]: every Mac that may hold attention, reachable or not; anything else never holds it. */
    @Synchronized
    fun evaluate(candidates: List<AttentionCandidate>, nowMs: Long): Step {
        val previous = target
        val current = previous?.let { id -> candidates.firstOrNull { it.deviceId == id } }
        var recheck: Long? = null
        val next = when {
            current != null && current.reachable -> previous.also { lostAtMs = null }
            current != null -> {
                val lostAt = lostAtMs ?: nowMs.also { lostAtMs = it }
                if (nowMs - lostAt < graceMs) {
                    recheck = lostAt + graceMs
                    previous
                } else {
                    lostAtMs = null
                    best(candidates)
                }
            }
            // No attention Mac, or it is no longer a candidate at all (forgotten, alerts turned off).
            else -> best(candidates).also { lostAtMs = null }
        }
        target = next
        return Step(next, next != previous, recheck)
    }

    /**
     * An authenticated user action from [deviceId]. It takes attention when it is a reachable
     * candidate, unless the anti ping-pong rules refuse it. True when attention moved to it.
     */
    @Synchronized
    fun claim(deviceId: String, candidates: List<AttentionCandidate>, nowMs: Long): Boolean {
        val holder = target
        val previousClaim = holder?.let(lastClaimMs::get)
        lastClaimMs[deviceId] = nowMs
        if (candidates.none { it.deviceId == deviceId && it.reachable }) return false
        if (holder == deviceId) {
            lostAtMs = null
            return false
        }
        if (holder != null && previousClaim != null && nowMs - previousClaim < holderQuietMs) return false
        val switches = claimSwitches.getOrPut(deviceId, ::mutableListOf)
        switches.removeAll { nowMs - it >= claimWindowMs }
        if (switches.size >= claimSwitchesPerWindow) return false
        switches += nowMs
        target = deviceId
        lostAtMs = null
        return true
    }

    /** Forget: nothing of [deviceId] stays (claim history included). */
    @Synchronized
    fun forget(deviceId: String) {
        lastClaimMs.remove(deviceId)
        claimSwitches.remove(deviceId)
        if (target == deviceId) {
            target = null
            lostAtMs = null
        }
    }

    private fun best(candidates: List<AttentionCandidate>): String? = candidates
        .filter { it.reachable }
        .minWithOrNull(compareBy<AttentionCandidate>({ !it.tcp }, { it.order }, { it.deviceId }))
        ?.deviceId

    companion object {
        /** Both transports lost: the attention Mac keeps attention this long (a sleep, a short outage). */
        const val LOSS_GRACE_MS = 20_000L
        const val HOLDER_QUIET_MS = 10_000L
        const val CLAIM_WINDOW_MS = 10 * 60_000L
        const val CLAIM_SWITCHES_PER_WINDOW = 3
    }
}
