package dev.bridgey.android

/**
 * Whether the end of an authenticated TLS session is an outage worth a reconnect. A session that was replaced by another connection, lost the
 * arbitration or was aborted (Forget, Reset Identity) is not: reconnecting would compete with the connection that replaced it. Every other end reconnects as
 * before, including LOCAL_CLOSE: this phone closes the TLS session itself when the network goes away (closeReason NETWORK_LOST) and leaves the outage record and
 * the reconnect to the read loop's teardown, which this now runs.
 */
internal fun tlsEndReconnects(end: TlsEnd): Boolean = end != TlsEnd.SUPERSEDED && end != TlsEnd.DUPLICATE && end != TlsEnd.ABORTED

/**
 * Ends [session] exactly once. Taking it out of the table is the claim: of several concurrent enders (the TLS registry's end, the read loop, a user action) only the one
 * that detaches it runs [teardown]; the others find it gone and only close it. If [teardown] throws the session is closed all the same, so a failed cleanup never leaves a
 * live connection behind; the slot is already free, because detaching came first.
 */
internal fun <S : Any> endOnce(peers: PeerSessionManager<S>, session: S, close: () -> Unit, teardown: (PeerDetached) -> Unit) {
    val detached = peers.detach(session)
    if (detached == null) {
        close()
        return
    }
    try {
        teardown(detached)
    } catch (t: Throwable) {
        runCatching(close)
        throw t
    }
}

/**
 * The TLS registry's `ended` event for a session that is still in the table. The registry delivers `ended(A)` before `registered(B)` when B replaces A, and the arbitration
 * rejects a candidate while the older session is still connected, so A must be out of the table when this returns. The registry calls this outside its own lock.
 *
 * [end] is the coordinator's teardown. If it fails before it detached the session, [wake] hands the session to its read loop, which ends it the usual way.
 */
internal class TlsSessionEnds<S : Any>(
    private val peers: PeerSessionManager<S>,
    private val tlsOf: (S) -> TlsSession,
    private val end: (S, TlsEnd) -> Unit,
    private val wake: (S) -> Unit,
) {
    fun ended(tls: TlsSession, reason: TlsEnd) {
        // The exact TLS session, never the device: a late event of an older session finds nothing and cannot end a newer one.
        val session = peers.identifiedSessions().firstOrNull { tlsOf(it) === tls } ?: return
        try {
            end(session, reason)
        } catch (t: Throwable) {
            wake(session)
            throw t
        }
    }
}
