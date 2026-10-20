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
internal class MediaContinuityBle {
    /**
     * [tokens]: deviceId -> token (the session, or the link). [releasedOverLink]: Macs that were
     * candidates over their link only and are not any more while that link is still up (media turned
     * off here): they get one "no session" state over the link - features.update cannot travel over
     * BLE, so without it their player would stay frozen.
     */
    data class Candidates(val tokens: Map<String, Any>, val releasedOverLink: Set<String>)

    /** Macs that were TCP candidates and have not been fully lost (no session and no link) since. */
    private val rememberedTcpCandidates = mutableSetOf<String>()
    private var lastOverLink = emptySet<String>()
    /** One stable token per BLE link session: the target tracker reconciles once per new link. */
    private val linkTokens = mutableMapOf<String, Pair<String, Any>>()

    /**
     * [tcp]: deviceId -> connected session for every TCP candidate; [bleLinks]: deviceId -> link
     * session of every authenticated BLE link. Returns deviceId -> token (the session, or the link).
     */
    @Synchronized fun candidates(tcp: Map<String, Any>, bleLinks: Map<String, String>, locallyAllowed: (String) -> Boolean): Candidates {
        rememberedTcpCandidates += tcp.keys
        rememberedTcpCandidates.retainAll { it in tcp || (it in bleLinks && locallyAllowed(it)) }
        linkTokens.keys.retainAll(bleLinks.keys)
        val overBle = rememberedTcpCandidates.filter { it !in tcp }.associateWith { id ->
            val session = bleLinks.getValue(id)
            linkTokens[id]?.takeIf { it.first == session }?.second ?: Any().also { linkTokens[id] = session to it }
        }
        val released = lastOverLink.filter { it !in overBle && it !in tcp && it in bleLinks }.toSet()
        lastOverLink = overBle.keys
        return Candidates(tcp + overBle, released)
    }

    /** The Mac was forgotten: nothing of it is kept. */
    @Synchronized fun forget(deviceId: String) {
        rememberedTcpCandidates -= deviceId
        linkTokens -= deviceId
        lastOverLink = lastOverLink - deviceId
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
