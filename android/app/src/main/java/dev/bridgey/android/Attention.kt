package dev.bridgey.android

// MULTI-MAC ATTENTION, PHASE 1 + PHASE 2 TRACKER RULES (plan: multi-mac-attention.md,
// plan/specs/multi-mac-attention-phase2-tech-spec.md). The wire side of Phase 2 (reports, epochs,
// challenge-response, attention.setting) is not here yet; this class holds the pure decision rules.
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

/** What a Mac last reported about itself (spec 3.1 R[mac]); [UNKNOWN] for a Mac without the capability. */
internal enum class MacState { UNKNOWN, UNLOCKED, LOCKED, AWAY }

/** Strong claim: a deliberate use of Telun (also the implicit claims); input claim: sustained input (spec 4.2). */
internal enum class ClaimKind { STRONG, INPUT }

/** A call that freezes the holder (spec 4.4): claims from another Mac are dropped; an ongoing call is never moved. */
internal data class CallLock(val deviceId: String, val ongoing: Boolean)

/**
 * One Mac that may hold attention: trusted, phone alerts allowed for it (local grant and its
 * capability), with its current routes. [order] is its TCP connection order (earlier first);
 * Int.MAX_VALUE without a session. [state] is what the Mac last reported (Phase 2).
 */
internal data class AttentionCandidate(
    val deviceId: String,
    val tcp: Boolean,
    val ble: Boolean,
    val order: Int = Int.MAX_VALUE,
    val state: MacState = MacState.UNKNOWN,
) {
    val reachable: Boolean get() = tcp || ble

    /** Reachable and not asleep: may be chosen as the holder (spec R-F1). */
    val eligible: Boolean get() = reachable && state != MacState.AWAY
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
    state: MacState = MacState.UNKNOWN,
): AttentionCandidate? = when (sessionOffers ?: lastSessionOffers) {
    false -> null
    true -> AttentionCandidate(deviceId, tcp = sessionOrder != null, ble = ble, order = sessionOrder ?: Int.MAX_VALUE, state = state)
}

/**
 * The committed attention Mac and how it changes. Pure (time is passed in) and thread-safe.
 *
 * Anti ping-pong (security review 2026-11-30, A2, widened by the Phase 2 reviews 6.4 and 6.5):
 *  - A strong claim from another Mac is refused while the attention Mac itself claimed within
 *    [holderQuietMs] (T2). The holder renews that quiet window at most once per [holderRenewMs]
 *    (R-C6), so a rival always has a window. An input claim ignores T2 but waits [dwellMs] after
 *    every change of holder (T4); a strong claim does not wait for the dwell.
 *  - Per Device ID and [claimWindowMs]: at most [claimSwitchesPerWindow] strong switches, at most
 *    [inputSwitchesPerWindow] input switches, and at most [totalSwitchesPerWindow] together (R-C5, OD-26).
 *    A manual choice (R-M1) is never counted.
 *  - A manual choice, and switching automatic switching back on, protect the holder from any claim
 *    for [dwellMs] (N3).
 *  - With automatic switching off (R-T1) claims are neither applied nor recorded (R-T2); only the
 *    fallback (loss of the holder) and the manual choice move attention.
 */
internal class AttentionTracker(
    private val graceMs: Long = LOSS_GRACE_MS,
    private val holderQuietMs: Long = HOLDER_QUIET_MS,
    private val claimWindowMs: Long = CLAIM_WINDOW_MS,
    private val claimSwitchesPerWindow: Int = CLAIM_SWITCHES_PER_WINDOW,
    private val inputSwitchesPerWindow: Int = INPUT_SWITCHES_PER_WINDOW,
    private val totalSwitchesPerWindow: Int = TOTAL_SWITCHES_PER_WINDOW,
    private val holderRenewMs: Long = HOLDER_RENEW_MS,
    private val dwellMs: Long = DWELL_MS,
) {
    /** [recheckAtMs]: when the evaluation must run again because a grace period ends. */
    data class Step(val target: String?, val changed: Boolean, val recheckAtMs: Long?)

    @Volatile var target: String? = null
        private set

    /** True while the holder was chosen by the user (R-M2); cleared by any other change of holder. */
    @Volatile var manual: Boolean = false
        private set

    /** True while the holder got attention from a claim or the user's choice, false after a fallback (`using` or `fallback` in attention.state). */
    @Volatile var byClaim: Boolean = false
        private set

    /** Automatic switching by claims (R-T1). The default is on. */
    @Volatile var autoSwitching: Boolean = true
        private set

    private var lostAtMs: Long? = null
    private var lastSwitchAtMs: Long? = null
    private var protectUntilMs: Long = Long.MIN_VALUE
    private var callLock: CallLock? = null

    /** Freshest valid claim per Mac (R-F3): ordering input of the fallback, written even when a switch is refused. */
    private val lastClaimMs = mutableMapOf<String, Long>()

    /** T2 base per Mac: when its own claim last renewed the quiet window (R-C6). */
    private val quietBaseMs = mutableMapOf<String, Long>()
    private val strongSwitches = mutableMapOf<String, MutableList<Long>>()
    private val inputSwitches = mutableMapOf<String, MutableList<Long>>()

    /** [candidates]: every Mac that may hold attention, reachable or not; anything else never holds it. */
    @Synchronized
    fun evaluate(candidates: List<AttentionCandidate>, nowMs: Long): Step {
        val previous = target
        val current = previous?.let { id -> candidates.firstOrNull { it.deviceId == id } }
        val ongoing = callLock?.takeIf { it.deviceId == previous }?.ongoing == true
        var recheck: Long? = null
        val next = when {
            // T-2/T-3: the holder reported away; an ongoing call is never moved (T-4).
            current != null && current.state == MacState.AWAY && !ongoing -> best(candidates).also { lostAtMs = null }
            current != null && current.reachable -> previous.also { lostAtMs = null }
            current != null -> {
                val lostAt = lostAtMs ?: nowMs.also { lostAtMs = it }
                if (nowMs - lostAt < graceMs) {
                    recheck = lostAt + graceMs
                    previous
                } else if (ongoing) {
                    previous // T-8: an ongoing call keeps its holder
                } else {
                    lostAtMs = null
                    best(candidates)
                }
            }
            // No attention Mac, or it is no longer a candidate at all (forgotten, alerts turned off).
            else -> best(candidates).also { lostAtMs = null }
        }
        if (next != previous) holderChanged(next, nowMs)
        target = next
        return Step(next, next != previous, recheck)
    }

    /**
     * An authenticated user action from [deviceId]. It takes attention when it is an eligible
     * candidate, unless the anti ping-pong rules refuse it. True when attention moved to it.
     */
    @Synchronized
    fun claim(
        deviceId: String,
        candidates: List<AttentionCandidate>,
        nowMs: Long,
        kind: ClaimKind = ClaimKind.STRONG,
    ): Boolean {
        if (!autoSwitching) return false // R-T2: nothing is recorded either
        val claimer = candidates.firstOrNull { it.deviceId == deviceId } ?: return false
        if (!claimer.eligible) return false
        // A Phase 2 Mac that reports anything but unlocked cannot claim (3.6); a Mac that does not report
        // (UNKNOWN: Phase 1 or no snapshot yet) keeps the Phase 1 behaviour (K10).
        if (claimer.state != MacState.UNKNOWN && claimer.state != MacState.UNLOCKED) return false
        val holder = target
        lastClaimMs[deviceId] = nowMs
        if (holder == deviceId) {
            lostAtMs = null
            // R-C6: the holder renews the quiet window at most once per holderRenewMs.
            val base = quietBaseMs[deviceId]
            if (base == null || nowMs - base >= holderRenewMs) quietBaseMs[deviceId] = nowMs
            return false
        }
        if (callLock != null) return false // T-11: dropped, never queued
        if (holder != null) {
            if (nowMs < protectUntilMs) return false // N3: the user's choice is protected
            when (kind) {
                ClaimKind.STRONG -> {
                    val base = quietBaseMs[holder]
                    if (base != null && nowMs - base < holderQuietMs) return false
                }
                ClaimKind.INPUT -> {
                    val switchedAt = lastSwitchAtMs
                    if (switchedAt != null && nowMs - switchedAt < dwellMs) return false
                }
            }
        }
        val own = (if (kind == ClaimKind.STRONG) strongSwitches else inputSwitches).getOrPut(deviceId, ::mutableListOf)
        val other = (if (kind == ClaimKind.STRONG) inputSwitches else strongSwitches).getOrPut(deviceId, ::mutableListOf)
        own.removeAll { nowMs - it >= claimWindowMs }
        other.removeAll { nowMs - it >= claimWindowMs }
        val ownLimit = if (kind == ClaimKind.STRONG) claimSwitchesPerWindow else inputSwitchesPerWindow
        if (own.size >= ownLimit || own.size + other.size >= totalSwitchesPerWindow) return false
        own += nowMs
        quietBaseMs[deviceId] = nowMs
        holderChanged(deviceId, nowMs)
        byClaim = true
        target = deviceId
        lostAtMs = null
        return true
    }

    /**
     * R-M1: the user chose [deviceId] on the phone. It becomes the holder at once, past T2, dwell and
     * the switch limits (and without counting toward them), but not past eligibility or a call lock.
     * The choice is protected from claims for [dwellMs] (N3). True when it was applied.
     */
    @Synchronized
    fun chooseManually(deviceId: String, candidates: List<AttentionCandidate>, nowMs: Long): Boolean {
        if (callLock != null) return false
        if (candidates.none { it.deviceId == deviceId && it.eligible }) return false
        if (target != deviceId) holderChanged(deviceId, nowMs) else lastSwitchAtMs = nowMs
        target = deviceId
        lostAtMs = null
        manual = true
        byClaim = true
        protectUntilMs = nowMs + dwellMs
        quietBaseMs[deviceId] = nowMs
        return true
    }

    /**
     * OD-29, security review S-2/S-7: a Mac asked to be the attention Mac ("Send alerts here"). Unlike the user's own
     * choice on the phone it is only honoured while automatic switching is on, from an unlocked eligible Mac that does
     * not hold attention, outside a call and outside the protection of a choice already made (N3). It is not "chosen by
     * the user" (no label) and it does not count toward the claim limits.
     */
    @Synchronized
    fun switchOnRequest(deviceId: String, candidates: List<AttentionCandidate>, nowMs: Long): Boolean {
        if (!autoSwitching || callLock != null || target == deviceId) return false
        val requester = candidates.firstOrNull { it.deviceId == deviceId } ?: return false
        if (!requester.eligible || requester.state != MacState.UNLOCKED) return false
        if (target != null && nowMs < protectUntilMs) return false
        holderChanged(deviceId, nowMs)
        target = deviceId
        lostAtMs = null
        byClaim = true
        protectUntilMs = nowMs + dwellMs
        quietBaseMs[deviceId] = nowMs
        return true
    }

    /** R-T1: automatic switching on or off. Turning it back on protects the holder like a manual choice (N3). */
    @Synchronized
    fun setAutoSwitching(enabled: Boolean, nowMs: Long) {
        if (enabled && !autoSwitching) {
            protectUntilMs = nowMs + dwellMs
            lastSwitchAtMs = nowMs
        }
        autoSwitching = enabled
    }

    /** Whether a call freezes [deviceId] as the holder (reported to it as `r:call`). */
    @Synchronized
    fun callLockedFor(deviceId: String): Boolean = callLock?.deviceId == deviceId

    /** The call lock of the holder (spec 4.4); null when no call freezes it. */
    @Synchronized
    fun setCallLock(lock: CallLock?) {
        callLock = lock
    }

    /** Forget: nothing of [deviceId] stays (claim history included). */
    @Synchronized
    fun forget(deviceId: String) {
        lastClaimMs.remove(deviceId)
        quietBaseMs.remove(deviceId)
        strongSwitches.remove(deviceId)
        inputSwitches.remove(deviceId)
        if (callLock?.deviceId == deviceId) callLock = null
        if (target == deviceId) {
            target = null
            lostAtMs = null
            manual = false
            protectUntilMs = Long.MIN_VALUE
        }
    }

    /** Every change of holder starts the dwell and ends a manual choice (R-C3, R-M2). */
    private fun holderChanged(next: String?, nowMs: Long) {
        lastSwitchAtMs = nowMs
        manual = false
        byClaim = false
        protectUntilMs = Long.MIN_VALUE
        if (next == null) lostAtMs = null
    }

    /**
     * R-F1: eligible, then unlocked before unknown before locked, then (R-T2: only with automatic
     * switching on) the freshest valid claim, then TCP before BLE, connection order, Device ID. K8: inside
     * the unknown class TCP stays before the claim, as in Phase 1.
     */
    private fun best(candidates: List<AttentionCandidate>): String? = candidates
        .filter { it.eligible }
        .minWithOrNull(
            compareBy<AttentionCandidate> { stateRank(it.state) }
                .thenBy { if (it.state == MacState.UNKNOWN) !it.tcp else false }
                .thenByDescending { if (autoSwitching) lastClaimMs[it.deviceId] ?: Long.MIN_VALUE else Long.MIN_VALUE }
                .thenBy { !it.tcp }
                .thenBy { it.order }
                .thenBy { it.deviceId },
        )
        ?.deviceId

    private fun stateRank(state: MacState) = when (state) {
        MacState.UNLOCKED -> 0
        MacState.UNKNOWN -> 1
        MacState.LOCKED -> 2
        MacState.AWAY -> 3
    }

    companion object {
        /** Both transports lost: the attention Mac keeps attention this long (a sleep, a short outage). */
        const val LOSS_GRACE_MS = 20_000L
        const val HOLDER_QUIET_MS = 10_000L

        /** R-C6: the holder renews [HOLDER_QUIET_MS] by its own claim at most this often (value to confirm). */
        const val HOLDER_RENEW_MS = 30_000L

        /** T4: an input claim waits this long after every change of holder; a manual choice is protected as long. */
        const val DWELL_MS = 60_000L
        const val CLAIM_WINDOW_MS = 10 * 60_000L
        const val CLAIM_SWITCHES_PER_WINDOW = 3
        const val INPUT_SWITCHES_PER_WINDOW = 6

        /** R-C5 / OD-26: strong and input switches together. */
        const val TOTAL_SWITCHES_PER_WINDOW = 6
    }
}
