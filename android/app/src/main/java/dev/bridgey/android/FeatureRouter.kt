package dev.bridgey.android

import org.json.JSONObject

/**
 * UP-3 POC (2026-11-23): the checks every feature message repeated after the handshake, in one
 * place. The upstream design had each `receiveX` copy them (connected, this session, a new message
 * id, decrypt with the session key, bounded JSON, version 1) and end the whole session on any
 * fault. Here a feature registers its kinds once and gets only a checked [Inbound]; a broken
 * message is dropped unless the kind keeps the old behaviour ([Invalid.END_SESSION]).
 *
 * Handshake kinds (pairing.*, qrpair.*) never come here: they stay with the session code.
 * Crypto is unchanged: [decrypt] is the existing session decrypt, passed in so the router is
 * tested without a network or keys.
 */
internal class FeatureRouter(private val decrypt: (key: ByteArray, nonce: String, ciphertext: String) -> ByteArray?) {
    /** What a broken message does: dropped (the new default), or the session ends (upstream behaviour). */
    enum class Invalid { DROP, END_SESSION }

    /** What the router needs to know about the session a message came on. */
    interface SessionView {
        val id: String
        val pairingKey: ByteArray?
        /** TLS STEP 3: an authenticated TLS session carries the payload as is (`payload`), never a V1 envelope. */
        val isTls: Boolean get() = false
        val connected: Boolean
        val routed: Boolean
        /** The authenticated sender, null before identify. */
        val senderDeviceId: String?
        fun acceptMessageId(id: String): Boolean
    }

    /** A checked message: decrypted, bounded, version 1, from a sender allowed for its kind. */
    data class Inbound(val kind: String, val sender: String, val messageId: String, val payload: JSONObject,
                       /** The checked session itself (R1: handlers never re-read the routed one). */
                       val session: SessionView? = null)

    sealed interface Outcome {
        data object Handled : Outcome
        /** No route for this kind: the old `when` still handles it. */
        data object NotMine : Outcome
        data class Dropped(val reason: String) : Outcome
        data class EndSession(val reason: String) : Outcome
    }

    /** A kind comes from the routed Mac only, unless it is [anyPeer]: then from any connected, identified
     *  peer, and the handler decides who may use it (Phone & Messages: the Macs the user allowed). */
    private class Route(val maxBytes: Int, val invalid: Invalid, val anyPeer: Boolean, val handle: (Inbound) -> Unit)

    private val routes = mutableMapOf<String, Route>()

    val kinds: Set<String> get() = routes.keys

    fun register(
        vararg kinds: String,
        maxBytes: Int = 8_192,
        invalid: Invalid = Invalid.DROP,
        anyPeer: Boolean = false,
        handle: (Inbound) -> Unit,
    ) {
        kinds.forEach { kind ->
            require(!kind.startsWith("pairing.") && !kind.startsWith("qrpair.")) { "handshake kinds stay with the session" }
            require(kind !in routes) { "$kind registered twice" }
            routes[kind] = Route(maxBytes, invalid, anyPeer, handle)
        }
    }

    fun dispatch(session: SessionView, kind: String, sessionId: String?, messageId: String?, nonce: String?, ciphertext: String?,
                 payload: String? = null): Outcome {
        val route = routes[kind] ?: return Outcome.NotMine
        // Not for this session (yet), or a repeat: ignored silently, as before.
        if (!session.connected || sessionId != session.id) return Outcome.Dropped("not this session")
        if (!route.anyPeer && !session.routed) return Outcome.Dropped("not the routed peer")
        val sender = session.senderDeviceId ?: return Outcome.Dropped("sender not identified")
        val key = if (session.isTls) null else session.pairingKey ?: return Outcome.Dropped("no session key")
        // As before: a message without a usable id is ignored, never a reason to end the session.
        if (messageId.isNullOrEmpty() || messageId.length > 64) return Outcome.Dropped("bad message id")
        if (!session.acceptMessageId(messageId)) return Outcome.Dropped("replayed")
        val plaintext = if (key == null) {
            val plain = payload ?: return invalid(route, "no payload")
            runCatching { java.util.Base64.getDecoder().decode(plain) }.getOrNull() ?: return invalid(route, "bad payload")
        } else {
            if (nonce == null || ciphertext == null) return invalid(route, "no envelope")
            decrypt(key, nonce, ciphertext) ?: return invalid(route, "does not decrypt")
        }
        if (plaintext.size > route.maxBytes) return invalid(route, "too large")
        val payload = runCatching { JSONObject(plaintext.toString(Charsets.UTF_8)) }.getOrNull()
            ?: return invalid(route, "not JSON")
        if (payload.optInt("version", -1) != 1) return invalid(route, "unknown version")
        // A feature's own bug ends neither the session nor the reader thread.
        return runCatching { route.handle(Inbound(kind, sender, messageId, payload, session)) }
            .fold({ Outcome.Handled }, { Outcome.Dropped("handler failed: ${it.javaClass.simpleName}") })
    }

    private fun invalid(route: Route, reason: String): Outcome =
        if (route.invalid == Invalid.END_SESSION) Outcome.EndSession(reason) else Outcome.Dropped(reason)
}
