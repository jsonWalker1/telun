package dev.bridgey.android

import org.json.JSONObject

// MULTI-MAC ATTENTION, PHASE 2: WHAT A MAC REPORTS ABOUT ITSELF (spec 6.1, 3.6, OD-1)
//
// A Mac is a sensor: it reports its state (`attention.report`: unlocked, locked or away) and, when the user
// acts on it, a claim. The phone decides. The epoch and the sequence number are not authentication (the
// transport authenticates the sender); they only reject duplicates, reordering between transports and
// leftovers of an old app instance. A claim is fresh only when it answers a one-time challenge the phone
// issued to that Mac moments ago (OD-1), so a delayed or replayed claim is dropped.
//
// Pure (time and randomness are passed in), thread-safe, memory only (A7): nothing here is persisted.

/** A decoded `attention.report` (Mac to phone). [claim] and [challenge] only together make a claim; a claim without a challenge is its intent. */
internal data class AttentionReport(
    val epoch: String,
    val sequence: Long,
    val state: MacState,
    val claim: ClaimKind?,
    val challenge: String?,
)

/** The strict schema of `attention.report` (A4): exact fields, types and lengths; anything else is rejected. */
internal fun parseAttentionReport(payload: JSONObject): AttentionReport? {
    val allowed = setOf("v", "k", "e", "n", "st", "c", "ch")
    if (payload.keys().asSequence().any { it !in allowed }) return null
    if (payload.opt("v") != 1 || payload.opt("k") != "attention.report") return null
    val epoch = payload.opt("e") as? String ?: return null
    if (!EPOCH.matches(epoch)) return null
    val sequence = when (val n = payload.opt("n")) {
        is Int -> n.toLong()
        is Long -> n
        else -> return null
    }
    if (sequence < 1 || sequence > MAX_SEQUENCE) return null
    val state = when (payload.opt("st")) {
        "unlocked" -> MacState.UNLOCKED
        "locked" -> MacState.LOCKED
        "away" -> MacState.AWAY
        else -> return null
    }
    val claim = when (val c = payload.opt("c")) {
        null -> null
        "strong" -> ClaimKind.STRONG
        "input" -> ClaimKind.INPUT
        else -> return null
    }
    val challenge = when (val ch = payload.opt("ch")) {
        null -> null
        is String -> ch.takeIf { CHALLENGE.matches(it) } ?: return null
        else -> return null
    }
    if (challenge != null && claim == null) return null // a challenge only answers a claim
    return AttentionReport(epoch, sequence, state, claim, challenge)
}

/**
 * A decoded `attention.setting` (Mac to phone, R-SET1, OD-29): a request, never a command. Exactly one of
 * [auto] (turn automatic switching on or off) and [use] (send phone alerts to this Mac now).
 */
internal data class AttentionSettingRequest(val epoch: String, val sequence: Long, val auto: Boolean?, val use: Boolean)

/** The strict schema of `attention.setting`: exact fields and types, exactly one of `auto` and `use` (use is only ever true). */
internal fun parseAttentionSetting(payload: JSONObject): AttentionSettingRequest? {
    val allowed = setOf("v", "k", "e", "n", "auto", "use")
    if (payload.keys().asSequence().any { it !in allowed }) return null
    if (payload.opt("v") != 1 || payload.opt("k") != "attention.setting") return null
    val epoch = payload.opt("e") as? String ?: return null
    if (!EPOCH.matches(epoch)) return null
    val sequence = when (val n = payload.opt("n")) {
        is Int -> n.toLong()
        is Long -> n
        else -> return null
    }
    if (sequence < 1 || sequence > MAX_SEQUENCE) return null
    val auto = when (val a = payload.opt("auto")) {
        null -> null
        is Boolean -> a
        else -> return null
    }
    val use = when (val u = payload.opt("use")) {
        null -> false
        true -> true
        else -> return null
    }
    if ((auto != null) == use) return null // exactly one of the two
    return AttentionSettingRequest(epoch, sequence, auto, use)
}

private val EPOCH = Regex("[0-9a-f]{16}")
private val CHALLENGE = Regex("[0-9a-f]{16}")
private const val MAX_SEQUENCE = (1L shl 53) - 1

internal class AttentionReports(
    private val challengeTtlMs: Long = CHALLENGE_TTL_MS,
    private val challengeGapMs: Long = CHALLENGE_GAP_MS,
    private val retiredEpochs: Int = RETIRED_EPOCHS,
    private val adoptionsPerWindow: Int = ADOPTIONS_PER_WINDOW,
    private val adoptionWindowMs: Long = ADOPTION_WINDOW_MS,
) {
    /** Why a report was dropped; only counts leave this class (R-E11, A7). */
    enum class Reason { DUPLICATE, STALE_N, RETIRED_EPOCH, NEW_EPOCH_CLAIM, ADOPT_LIMIT, CHALLENGE_INVALID, CHALLENGE_RATE, CLAIM_NOT_UNLOCKED, SETTING_EPOCH }

    sealed interface Result {
        data class Dropped(val reason: Reason) : Result

        /** Accepted as a state only (a snapshot or a change); never switches anything. */
        data class Accepted(val state: MacState) : Result

        /** A claim's intent was accepted: send [challenge] to that Mac only. */
        data class Challenge(val challenge: String, val state: MacState) : Result

        /** A claim whose challenge answered: [kind] goes on to the tracker's rules. */
        data class Claim(val kind: ClaimKind, val state: MacState) : Result
    }

    private class Entry {
        var epoch: String? = null
        var lastSequence = 0L
        val retired = ArrayDeque<String>()
        val adoptions = ArrayDeque<Long>()
        var state = MacState.UNKNOWN
        var challenge: String? = null
        var challengeIssuedAtMs = 0L
        var lastChallengeAtMs: Long? = null
    }

    private val entries = mutableMapOf<String, Entry>()
    private val counts = mutableMapOf<String, Int>()

    /** What [deviceId] last reported; UNKNOWN until it reports (a Mac without Phase 2, or after Forget or a restart). */
    @Synchronized
    fun state(deviceId: String): MacState = entries[deviceId]?.state ?: MacState.UNKNOWN

    /** Every Mac the ledger knows, so the coordinator can drop the ones that stopped being candidates (grant off, A3). */
    @Synchronized
    fun knownDevices(): Set<String> = entries.keys.toSet()

    /** True once a Mac has reported: its claims then come as reports, not as the Phase 1 implicit ones (K10). */
    @Synchronized
    fun hasReported(deviceId: String): Boolean = entries[deviceId]?.epoch != null

    @Synchronized
    fun accept(deviceId: String, report: AttentionReport, nowMs: Long, newChallenge: () -> String): Result {
        val entry = entries.getOrPut(deviceId, ::Entry)

        // (4) the ledger decides; nothing is written until the report is accepted.
        var adopt = false
        when {
            report.epoch == entry.epoch -> {
                if (report.sequence == entry.lastSequence) return drop(Reason.DUPLICATE)
                if (report.sequence < entry.lastSequence) return drop(Reason.STALE_N)
            }
            report.epoch in entry.retired -> return drop(Reason.RETIRED_EPOCH)
            report.claim != null -> return drop(Reason.NEW_EPOCH_CLAIM)
            else -> {
                entry.adoptions.removeAll { nowMs - it >= adoptionWindowMs }
                if (entry.adoptions.size >= adoptionsPerWindow) {
                    entry.state = MacState.UNKNOWN // F5: no stale unlocked or away stays
                    return drop(Reason.ADOPT_LIMIT)
                }
                adopt = true
            }
        }

        // (5) a claim is fresh only through its challenge (OD-1).
        val kind = report.claim
        var issued: String? = null
        if (kind != null) {
            if (report.state != MacState.UNLOCKED) return drop(Reason.CLAIM_NOT_UNLOCKED) // 3.6: a claim of a locked Mac is a contradiction
            if (report.challenge == null) {
                val last = entry.lastChallengeAtMs
                if (last != null && nowMs - last < challengeGapMs) return drop(Reason.CHALLENGE_RATE)
                issued = newChallenge()
                entry.challenge = issued
                entry.challengeIssuedAtMs = nowMs
                entry.lastChallengeAtMs = nowMs
            } else {
                val expected = entry.challenge
                val fresh = expected != null && expected == report.challenge && nowMs - entry.challengeIssuedAtMs <= challengeTtlMs
                entry.challenge = null // spent at the first attempt, successful or not
                if (!fresh) return drop(Reason.CHALLENGE_INVALID)
            }
        }

        // The report is accepted: the ledger and the state move together.
        if (adopt) {
            entry.epoch?.let {
                entry.retired.addLast(it)
                while (entry.retired.size > retiredEpochs) entry.retired.removeFirst()
            }
            entry.epoch = report.epoch
            entry.adoptions.addLast(nowMs)
            count("adopt")
        }
        entry.lastSequence = report.sequence
        entry.state = report.state
        count("accepted")
        return when {
            issued != null -> Result.Challenge(issued, report.state)
            kind != null -> Result.Claim(kind, report.state)
            else -> Result.Accepted(report.state)
        }
    }

    /**
     * R-SET1: a request goes through the same ledger as the reports but never adopts an epoch: only the epoch
     * this Mac's reports already established, with a sequence number beyond the last one. Null when accepted.
     */
    @Synchronized
    fun acceptRequest(deviceId: String, epoch: String, sequence: Long): Reason? {
        val entry = entries[deviceId]
        val reason = when {
            entry?.epoch == null || epoch != entry.epoch -> Reason.SETTING_EPOCH
            sequence == entry.lastSequence -> Reason.DUPLICATE
            sequence < entry.lastSequence -> Reason.STALE_N
            else -> null
        }
        if (reason != null) {
            count("dropped_" + reason.name.lowercase())
            return reason
        }
        entry!!.lastSequence = sequence
        count("setting_accepted")
        return null
    }

    /** Forget, or the grant turned off: the ledger, the state and any challenge of that Mac are gone (A3). */
    @Synchronized
    fun forget(deviceId: String) {
        entries.remove(deviceId)
    }

    /** A challenge in flight dies with the trust or the session it was issued for. */
    @Synchronized
    fun dropChallenge(deviceId: String) {
        entries[deviceId]?.challenge = null
    }

    /** Diagnostics: counts by reason, never an epoch, a sequence number or a state (R-E11, A7). */
    @Synchronized
    fun counts(): Map<String, Int> = counts.toMap()

    private fun drop(reason: Reason): Result {
        count("dropped_" + reason.name.lowercase())
        return Result.Dropped(reason)
    }

    private fun count(name: String) {
        counts[name] = (counts[name] ?: 0) + 1
    }

    companion object {
        /** T5: how long a challenge is good for, measured on the phone only. */
        const val CHALLENGE_TTL_MS = 5_000L

        /** At most one challenge per Mac per second. */
        const val CHALLENGE_GAP_MS = 1_000L
        const val RETIRED_EPOCHS = 8
        const val ADOPTIONS_PER_WINDOW = 4
        const val ADOPTION_WINDOW_MS = 10 * 60_000L
    }
}

/**
 * R-SET1: Macs asking the phone to turn automatic switching off. At most one waiting request per Mac, good
 * for [ttlMs] on the phone's own clock; at most [perWindow] per [windowMs] per Mac, so a Mac cannot loop the
 * prompt. Memory only; Forget or a lost session cancels.
 */
internal class AttentionSettingRequests(
    private val ttlMs: Long = TTL_MS,
    private val perWindow: Int = PER_WINDOW,
    private val windowMs: Long = WINDOW_MS,
) {
    private val waiting = mutableMapOf<String, Long>()
    private val history = mutableMapOf<String, ArrayDeque<Long>>()

    /** False when [deviceId] has used up its requests for the window; a new request replaces the waiting one. */
    @Synchronized
    fun submit(deviceId: String, nowMs: Long): Boolean {
        val times = history.getOrPut(deviceId, ::ArrayDeque)
        times.removeAll { nowMs - it >= windowMs }
        if (times.size >= perWindow) return false
        times.addLast(nowMs)
        waiting[deviceId] = nowMs
        return true
    }

    /** The Macs with a request still good at [nowMs]. */
    @Synchronized
    fun pending(nowMs: Long): Set<String> {
        waiting.entries.removeAll { nowMs - it.value > ttlMs }
        return waiting.keys.toSet()
    }

    /** True when [deviceId] had a request still good; it is spent either way. */
    @Synchronized
    fun resolve(deviceId: String, nowMs: Long): Boolean {
        val at = waiting.remove(deviceId) ?: return false
        return nowMs - at <= ttlMs
    }

    private val applied = mutableMapOf<String, ArrayDeque<Long>>()

    /** Security review S-2/S-4: requests that change the phone at once (`use`, `auto: true`) are limited per Mac like the waiting ones. */
    @Synchronized
    fun allowApply(deviceId: String, nowMs: Long): Boolean {
        val times = applied.getOrPut(deviceId, ::ArrayDeque)
        times.removeAll { nowMs - it >= windowMs }
        if (times.size >= perWindow) return false
        times.addLast(nowMs)
        return true
    }

    @Synchronized
    fun cancel(deviceId: String) {
        waiting.remove(deviceId)
    }

    @Synchronized
    fun forget(deviceId: String) {
        waiting.remove(deviceId)
        history.remove(deviceId)
        applied.remove(deviceId)
    }

    companion object {
        const val TTL_MS = 60_000L
        const val PER_WINDOW = 3
        const val WINDOW_MS = 10 * 60_000L
    }
}
