package dev.bridgey.android

/**
 * Which TCP pairing message a session may still accept (Security v2 review F12–F14).
 *
 * The handshake runs once per session: an offer only on a fresh incoming socket, an answer only on
 * our own dial, a confirm only while connecting/verifying. Anything else must never re-key or
 * re-authenticate a session — an injected `pairing.offer` on a connected session used to replace
 * its key with one the injector knows, without any signature check.
 */
internal object HandshakeGate {
    enum class Verdict {
        /** Process the message. */
        ACCEPT,
        /** Drop it silently (a late duplicate a legitimate peer may send). */
        IGNORE,
        /** Protocol violation: close the session. */
        REJECT,
    }

    /** `phase == null` means the session has not announced a deviceId yet (still pending). */
    fun verdict(
        kind: String,
        phase: PeerSessionPhase?,
        initiatedLocally: Boolean,
        hasPairingKey: Boolean,
        remoteConfirmed: Boolean,
        sessionMatches: Boolean,
    ): Verdict = when (kind) {
        "pairing.offer" ->
            if (isFreshPending(phase, hasPairingKey) && !initiatedLocally) Verdict.ACCEPT else Verdict.REJECT
        "pairing.answer" ->
            if (isFreshPending(phase, hasPairingKey) && initiatedLocally && sessionMatches) Verdict.ACCEPT else Verdict.REJECT
        "pairing.confirm" -> when {
            phase == PeerSessionPhase.CONNECTED || remoteConfirmed -> Verdict.IGNORE
            phase != null && hasPairingKey && sessionMatches -> Verdict.ACCEPT
            else -> Verdict.REJECT
        }
        "pairing.cancel" ->
            if (sessionMatches && phase != PeerSessionPhase.CONNECTED) Verdict.ACCEPT else Verdict.IGNORE
        else -> Verdict.ACCEPT
    }

    /** A session that has not identified itself and holds no pairing key yet. */
    private fun isFreshPending(phase: PeerSessionPhase?, hasPairingKey: Boolean): Boolean =
        phase == null && !hasPairingKey

    enum class Deadline { HANDSHAKE, VERIFICATION }

    /**
     * F15: which handshake deadline a session has passed, or null. Evaluated on its own timer and
     * measured from fixed points, so a peer's traffic can never hold a deadline off.
     */
    fun expiredDeadline(
        phase: PeerSessionPhase?,
        createdAtMillis: Long,
        verifyingSinceMillis: Long,
        nowMillis: Long,
        handshakeTimeoutMillis: Long,
        verificationTimeoutMillis: Long,
    ): Deadline? = when (phase) {
        null, PeerSessionPhase.CONNECTING ->
            if (nowMillis - createdAtMillis > handshakeTimeoutMillis) Deadline.HANDSHAKE else null
        PeerSessionPhase.VERIFYING ->
            if (nowMillis - verifyingSinceMillis > verificationTimeoutMillis) Deadline.VERIFICATION else null
        PeerSessionPhase.CONNECTED -> null
    }
}
