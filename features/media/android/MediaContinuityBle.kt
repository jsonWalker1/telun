package dev.bridgey.android

import org.json.JSONObject

// P5 Media Continuity over BLE (Android side, decisions only). The phone keeps sending its media
// state to its target Mac, and accepts that Mac's commands, over the authenticated BLE link to that
// SAME Mac while their TCP session is gone - only for a Mac that was an eligible media target over
// TCP (media offered, MD-10). The BLE link never stands in for a TCP session anywhere else.

/**
 * The MD-10 candidates: every Mac with a connected session (as before), plus a Mac that was a TCP
 * candidate and is now reachable only over its authenticated BLE link. The target rule itself
 * (preferred Mac, else routed, never a replacement) is unchanged.
 */
internal class MediaContinuityBle(private val graceMs: Long = UNREACHABLE_GRACE_MS) {
    /**
     * [tokens]: deviceId -> token (the session, or the link). [releasedOverLink]: Macs that were
     * candidates over their link only and are not any more while that link is still up (media turned
     * off here): they get one "no session" state over the link - features.update cannot travel over
     * BLE, so without it their player would stay frozen. [waiting]: Macs whose link dropped with no
     * session either, kept (as the same target) for the grace so a link that comes back resumes them.
     */
    data class Candidates(
        val tokens: Map<String, Any>, val releasedOverLink: Set<String>, val waiting: Set<String> = emptySet(),
        /** When the earliest waiting Mac's grace ends (re-evaluate then), null when none waits. */
        val graceEndsAtMs: Long? = null,
    )

    /** Macs that were TCP candidates and have not been fully lost (no session and no link) since. */
    private val rememberedTcpCandidates = mutableSetOf<String>()
    private var lastOverLink = emptySet<String>()
    /** One stable token per BLE link session: the target tracker reconciles once per new link. */
    private val linkTokens = mutableMapOf<String, Pair<String, Any>>()
    /** When a held Mac lost its link with no session (start of its grace), and its stable token meanwhile. */
    private val lostAt = mutableMapOf<String, Long>()
    private val waitingTokens = mutableMapOf<String, Any>()

    /**
     * [tcp]: deviceId -> connected session for every TCP candidate; [bleLinks]: deviceId -> link
     * session of every authenticated BLE link; [sessionUp]: every Mac with a connected session at all
     * (a Mac whose session is up but offers no media is never a candidate over its link). Returns
     * deviceId -> token (the session, or the link). A dropped link is a transport loss, not the end
     * of the Mac's role: a Mac that was a candidate over its link ONLY (the same condition as the
     * Mac's held player) stays the candidate, waiting with no transport, for [graceMs]. Any other
     * Mac that loses its transports is released at once, exactly as before.
     */
    @Synchronized fun candidates(
        tcp: Map<String, Any>, bleLinks: Map<String, String>, locallyAllowed: (String) -> Boolean,
        nowMs: Long = System.currentTimeMillis(), sessionUp: Set<String> = tcp.keys,
        /** The Mac's known media capability (persisted or features.link); null while unknown. */
        linkTakesMedia: (String) -> Boolean? = { null },
    ): Candidates {
        rememberedTcpCandidates += tcp.keys
        // PROD-37: the memory of TCP candidates lives only as long as the app; after a restart with no
        // Wi-Fi a Mac was never a candidate again, so its commands were refused (not_target). A Mac over
        // its authenticated link, without a session, that takes media (its persisted or link-sent
        // feature state) and is allowed here counts as one too.
        rememberedTcpCandidates += bleLinks.keys.filter { it !in sessionUp && locallyAllowed(it) && linkTakesMedia(it) == true }
        for (id in rememberedTcpCandidates) {
            if (id in tcp || id in bleLinks) lostAt -= id
            else if (id !in lostAt && id in lastOverLink && id !in waitingTokens) lostAt[id] = nowMs
        }
        rememberedTcpCandidates.retainAll { id ->
            id in tcp || (locallyAllowed(id) && (id in bleLinks || lostAt[id]?.let { nowMs - it < graceMs } == true) &&
                // Security review 2026-11-29 F3: a Mac kept over its link alone that no longer takes media
                // (its features.link said so) is released, not sent media state.
                (id !in bleLinks || linkTakesMedia(id) != false))
        }
        lostAt.keys.retainAll(rememberedTcpCandidates)
        waitingTokens.keys.retainAll(lostAt.keys)
        linkTokens.keys.retainAll(bleLinks.keys)
        val overBle = rememberedTcpCandidates.filter { it !in tcp && it !in sessionUp }.associateWith { id ->
            val session = bleLinks[id] ?: return@associateWith waitingTokens.getOrPut(id) { Any() }
            linkTokens[id]?.takeIf { it.first == session }?.second ?: Any().also { linkTokens[id] = session to it }
        }
        val released = lastOverLink.filter { it !in overBle && it !in tcp && it in bleLinks }.toSet()
        // Only link-carried candidates count for the next grace (a waiting Mac keeps its own start).
        lastOverLink = overBle.keys.filter { it in bleLinks || it in lostAt }.toSet()
        return Candidates(tcp + overBle, released, lostAt.keys.toSet(), lostAt.values.minOrNull()?.plus(graceMs))
    }

    /** The Mac was forgotten: nothing of it is kept. */
    @Synchronized fun forget(deviceId: String) {
        rememberedTcpCandidates -= deviceId
        linkTokens -= deviceId
        lostAt -= deviceId
        waitingTokens -= deviceId
        lastOverLink = lastOverLink - deviceId
    }

    companion object {
        /** Same as the Mac's MediaContinuityHold.unreachableGrace. */
        const val UNREACHABLE_GRACE_MS = 60_000L
    }
}

/**
 * P5: `media.remote.state` over BLE, latest wins. Players emit state callbacks in bursts (a track
 * start produced ~80 states within seconds, ~4 ms apart, in a real test); over BLE each is a
 * notification. States are versioned (generation/sequence) and complete, so an intermediate one
 * can be dropped safely: at most one per [minIntervalMs] per Mac, and the newest is always sent.
 * Actions and acks never pass through here.
 */
internal class BleMediaStateCoalescer(
    private val minIntervalMs: Long = 250,
    private val now: () -> Long = System::currentTimeMillis,
    private val schedule: (delayMs: Long, block: () -> Unit) -> Unit,
) {
    private val lastSentAt = mutableMapOf<String, Long>()
    private val pending = mutableMapOf<String, () -> Boolean>()

    /** True when sent now (and the send succeeded) or queued as the newest state for [deviceId]. */
    fun offer(deviceId: String, send: () -> Boolean): Boolean {
        val wait: Long
        synchronized(this) {
            val last = lastSentAt[deviceId]
            val t = now()
            if (deviceId !in pending && (last == null || t - last >= minIntervalMs)) {
                lastSentAt[deviceId] = t
                wait = -1
            } else {
                val first = deviceId !in pending
                pending[deviceId] = send
                if (!first) return true
                wait = maxOf(0, minIntervalMs - (t - (last ?: t)))
            }
        }
        if (wait < 0) return send()
        schedule(wait) { flush(deviceId) }
        return true
    }

    private fun flush(deviceId: String) {
        val send = synchronized(this) {
            lastSentAt[deviceId] = now()
            pending.remove(deviceId)
        } ?: return
        send()
    }

    @Synchronized fun forget(deviceId: String) {
        pending -= deviceId
        lastSentAt -= deviceId
    }
}

/**
 * The plaintext a media message may carry over BLE: unchanged when it fits; a `media.remote.state`
 * that does not fit drops only its `artwork` (the `artworkHash` stays - the Mac uses its cache, and
 * the next TCP resync sends the artwork again). Anything else that does not fit: null (not sent).
 */
internal fun bleMediaPlaintext(kind: String, payload: ByteArray, budget: Int = BleWire.MAX_MESSAGE_PLAINTEXT): ByteArray? {
    if (payload.size <= budget) return payload
    if (kind != "media.remote.state") return null
    val json = runCatching { JSONObject(String(payload, Charsets.UTF_8)) }.getOrNull() ?: return null
    if (json.remove("artwork") == null) return null
    return json.toString().toByteArray(Charsets.UTF_8).takeIf { it.size <= budget }
}
