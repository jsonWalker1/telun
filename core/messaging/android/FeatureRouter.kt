package dev.bridgey.android

import org.json.JSONObject

/**
 * UP-3 POC (2026-11-23): the checks every feature message repeated after the handshake, in one
 * place. The upstream design had each `receiveX` copy them (connected, this session, a new message
 * id, decrypt with the session key, bounded JSON, version 1) and end the whole session on any
 * fault. Here a feature registers its kinds once and gets only a checked [Inbound]; a broken
 * message is dropped unless the kind keeps the old behaviour ([Invalid.END_SESSION]).
 *
 * Core kinds (heartbeat, trust) never come here. The payload arrives as is in `payload`: the TLS session protects it.
 */
internal class FeatureRouter {
    /** What a broken message does: dropped (the new default), or the session ends (upstream behaviour). */
    enum class Invalid { DROP, END_SESSION }

    /** What the router needs to know about the session a message came on. */
    interface SessionView {
        val id: String
        val connected: Boolean
        /** This very session is authenticated, whichever device the phone routes to: what an [anyPeer] kind needs. */
        val peerConnected: Boolean get() = connected
        val routed: Boolean
        /** The authenticated sender, null before identify. */
        val senderDeviceId: String?
        fun acceptMessageId(id: String): Boolean
    }

    /** A checked message: decoded, bounded, version 1, from a sender allowed for its kind. */
    data class Inbound(val kind: String, val sender: String, val messageId: String, val payload: JSONObject,
                       /** The checked session itself (R1: handlers never re-read the routed one). */
                       val session: SessionView? = null,
                       /** The payload bytes as sent, for handlers that decode them themselves. Empty for a [Delivery.SIGNAL]. */
                       val raw: ByteArray = ByteArray(0))

    /** What a kind carries: a [PAYLOAD] (a new message id, a base64 JSON body), or only a [SIGNAL] (sender and this
     *  session; the handler reads what it needs from the message id, which may be empty). */
    enum class Delivery { PAYLOAD, SIGNAL }

    /** A handler throws this for a payload it cannot use: the message is [Outcome.Invalid], the session stays. */
    class Rejected(reason: String) : Exception(reason)

    sealed interface Outcome {
        data object Handled : Outcome
        /** No route for this kind: the old `when` still handles it. */
        data object NotMine : Outcome
        /** Not for this session, gated off, a repeat or without an id: ignored, never counted against the peer. */
        data class Dropped(val reason: String) : Outcome
        /** A message that failed its checks (broken body, unknown version, too large, a rejected payload): dropped and
         *  counted, the session stays (docs/protocol.md, "A message that fails its checks"). */
        data class Invalid(val reason: String) : Outcome
        data class EndSession(val reason: String) : Outcome
    }

    /** A kind comes from the routed Mac only, unless it is [anyPeer]: then from any connected, identified
     *  peer, and the handler decides who may use it (Phone & Messages: the Macs the user allowed). */
    private class Route(
        val maxBytes: Int, val invalid: Invalid, val anyPeer: Boolean, val delivery: Delivery,
        val requireVersion: Boolean, val gate: ((SessionView) -> Boolean)?, val handle: (Inbound) -> Unit,
    )

    private val routes = mutableMapOf<String, Route>()

    val kinds: Set<String> get() = routes.keys

    fun register(
        vararg kinds: String,
        maxBytes: Int = 8_192,
        invalid: Invalid = Invalid.DROP,
        anyPeer: Boolean = false,
        delivery: Delivery = Delivery.PAYLOAD,
        /** False for a kind whose body carries no `version` (battery, find). */
        requireVersion: Boolean = true,
        /** Runs first, before anything is consumed: false drops the message and may act (answer with our feature state). */
        gate: ((SessionView) -> Boolean)? = null,
        handle: (Inbound) -> Unit,
    ) {
        kinds.forEach { kind ->
            require(!kind.startsWith("pairing.") && !kind.startsWith("qrpair.")) { "handshake kinds stay with the session" }
            require(kind !in routes) { "$kind registered twice" }
            routes[kind] = Route(maxBytes, invalid, anyPeer, delivery, requireVersion, gate, handle)
        }
    }

    fun dispatch(session: SessionView, kind: String, sessionId: String?, messageId: String?, payload: String?): Outcome {
        val route = routes[kind] ?: return Outcome.NotMine
        if (route.gate?.invoke(session) == false) return Outcome.Dropped("gated off")
        // Not for this session (yet), or a repeat: ignored silently, as before.
        val up = if (route.anyPeer) session.peerConnected else session.connected
        if (!up || sessionId != session.id) return Outcome.Dropped("not this session")
        if (!route.anyPeer && !session.routed) return Outcome.Dropped("not the routed peer")
        val sender = session.senderDeviceId ?: return Outcome.Dropped("sender not identified")
        if (route.delivery == Delivery.SIGNAL) return run(route, Inbound(kind, sender, messageId.orEmpty(), JSONObject(), session))
        // As before: a message without a usable id is ignored, never a reason to end the session.
        if (messageId.isNullOrEmpty() || messageId.length > 64) return Outcome.Dropped("bad message id")
        if (!session.acceptMessageId(messageId)) return Outcome.Dropped("replayed")
        val plain = payload ?: return invalid(route, "no payload")
        val plaintext = runCatching { java.util.Base64.getDecoder().decode(plain) }.getOrNull() ?: return invalid(route, "bad payload")
        if (plaintext.size > route.maxBytes) return invalid(route, "too large")
        val payload = runCatching { JSONObject(plaintext.toString(Charsets.UTF_8)) }.getOrNull()
            ?: return invalid(route, "not JSON")
        if (route.requireVersion && payload.optInt("version", -1) != 1) return invalid(route, "unknown version")
        return run(route, Inbound(kind, sender, messageId, payload, session, plaintext))
    }

    /** A feature's own bug ends neither the session nor the reader thread; a rejected payload is [Outcome.Invalid]. */
    private fun run(route: Route, inbound: Inbound): Outcome =
        runCatching { route.handle(inbound) }.fold(
            { Outcome.Handled },
            { if (it is Rejected) invalid(route, it.message ?: "rejected") else Outcome.Dropped("handler failed: ${it.javaClass.simpleName}") },
        )

    private fun invalid(route: Route, reason: String): Outcome =
        if (route.invalid == Invalid.END_SESSION) Outcome.EndSession(reason) else Outcome.Invalid(reason)
}
