package dev.bridgey.android

import dev.bridgey.android.HandshakeGate.Verdict
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Security v2 review F12–F14: the pairing handshake runs once per session and can never re-key or
 * end a connected session.
 */
class HandshakeGateTest {
    private fun verdict(
        kind: String,
        phase: PeerSessionPhase?,
        initiatedLocally: Boolean = false,
        hasPairingKey: Boolean = false,
        remoteConfirmed: Boolean = false,
        sessionMatches: Boolean = true,
    ) = HandshakeGate.verdict(kind, phase, initiatedLocally, hasPairingKey, remoteConfirmed, sessionMatches)

    @Test
    fun offerAcceptedOnlyOnFreshIncomingSession() {
        assertEquals(Verdict.ACCEPT, verdict("pairing.offer", null))
        assertEquals(Verdict.REJECT, verdict("pairing.offer", null, initiatedLocally = true))
    }

    @Test
    fun offerOnIdentifiedOrConnectedSessionIsRejected() {
        // F12: an injected offer must not replace the key of an authenticated session.
        for (phase in PeerSessionPhase.values()) {
            assertEquals(Verdict.REJECT, verdict("pairing.offer", phase, hasPairingKey = true, remoteConfirmed = true))
        }
    }

    @Test
    fun answerAcceptedOnlyOnceOnOwnDial() {
        assertEquals(Verdict.ACCEPT, verdict("pairing.answer", null, initiatedLocally = true))
        assertEquals(Verdict.REJECT, verdict("pairing.answer", null, initiatedLocally = false))
        assertEquals(Verdict.REJECT, verdict("pairing.answer", null, initiatedLocally = true, sessionMatches = false))
        assertEquals(Verdict.REJECT, verdict("pairing.answer", null, initiatedLocally = true, hasPairingKey = true))
        assertEquals(Verdict.REJECT, verdict("pairing.answer", PeerSessionPhase.CONNECTED, initiatedLocally = true, hasPairingKey = true))
    }

    @Test
    fun confirmBeforeKeyExchangeIsRejected() {
        // F13: a confirm before the answer must not reach the (missing) pairing key.
        assertEquals(Verdict.REJECT, verdict("pairing.confirm", null, initiatedLocally = true))
        assertEquals(Verdict.REJECT, verdict("pairing.confirm", PeerSessionPhase.CONNECTING, hasPairingKey = false))
    }

    @Test
    fun confirmAcceptedWhileHandshaking() {
        assertEquals(Verdict.ACCEPT, verdict("pairing.confirm", PeerSessionPhase.CONNECTING, hasPairingKey = true))
        assertEquals(Verdict.ACCEPT, verdict("pairing.confirm", PeerSessionPhase.VERIFYING, hasPairingKey = true))
        assertEquals(Verdict.REJECT, verdict("pairing.confirm", PeerSessionPhase.VERIFYING, hasPairingKey = true, sessionMatches = false))
    }

    @Test
    fun duplicateOrLateConfirmIsIgnored() {
        assertEquals(Verdict.IGNORE, verdict("pairing.confirm", PeerSessionPhase.VERIFYING, hasPairingKey = true, remoteConfirmed = true))
        assertEquals(Verdict.IGNORE, verdict("pairing.confirm", PeerSessionPhase.CONNECTED, hasPairingKey = true, remoteConfirmed = true))
    }

    @Test
    fun cancelNeverEndsConnectedSession() {
        // F14: a plaintext cancel only ends a handshake in progress, and only for its own session id.
        assertEquals(Verdict.IGNORE, verdict("pairing.cancel", PeerSessionPhase.CONNECTED))
        assertEquals(Verdict.IGNORE, verdict("pairing.cancel", PeerSessionPhase.VERIFYING, sessionMatches = false))
        assertEquals(Verdict.ACCEPT, verdict("pairing.cancel", PeerSessionPhase.VERIFYING))
        assertEquals(Verdict.ACCEPT, verdict("pairing.cancel", null))
    }

    @Test
    fun remainingMatrixEdges() {
        assertEquals(Verdict.REJECT, verdict("pairing.offer", null, hasPairingKey = true))
        assertEquals(Verdict.REJECT, verdict("pairing.confirm", PeerSessionPhase.CONNECTING, hasPairingKey = true, sessionMatches = false))
        assertEquals(Verdict.IGNORE, verdict("pairing.confirm", PeerSessionPhase.VERIFYING, hasPairingKey = true, remoteConfirmed = true, sessionMatches = false))
        // A trusted reconnect stays in CONNECTING; the other side may still cancel it.
        assertEquals(Verdict.ACCEPT, verdict("pairing.cancel", PeerSessionPhase.CONNECTING))
    }

    private fun deadline(phase: PeerSessionPhase?, now: Long, created: Long = 0, verifyingSince: Long = 0) =
        HandshakeGate.expiredDeadline(phase, created, verifyingSince, now, handshakeTimeoutMillis = 30_000, verificationTimeoutMillis = 120_000)

    @Test
    fun handshakeDeadlineCountsFromSocketCreation() {
        assertNull(deadline(null, now = 30_000))
        assertEquals(HandshakeGate.Deadline.HANDSHAKE, deadline(null, now = 30_001))
        assertEquals(HandshakeGate.Deadline.HANDSHAKE, deadline(PeerSessionPhase.CONNECTING, now = 30_001))
    }

    @Test
    fun verificationDeadlineCountsFromPromptNotFromTraffic() {
        // F15: the code was shown at 5 s; only time since then counts, whatever the peer sends.
        assertNull(deadline(PeerSessionPhase.VERIFYING, now = 125_000, verifyingSince = 5_000))
        assertEquals(HandshakeGate.Deadline.VERIFICATION, deadline(PeerSessionPhase.VERIFYING, now = 125_001, verifyingSince = 5_000))
    }

    @Test
    fun connectedSessionHasNoHandshakeDeadline() {
        assertNull(deadline(PeerSessionPhase.CONNECTED, now = 10_000_000))
    }

    @Test
    fun malformedOfferOrAnswerIsAViolation() {
        // A pending socket must not get a second offer after a malformed first one, and an empty
        // deviceId must never reach identify().
        for (kind in listOf("pairing.offer", "pairing.answer")) {
            assertTrue(HandshakeGate.hasRequiredFields(kind, "peer", "key"))
            assertFalse(HandshakeGate.hasRequiredFields(kind, null, "key"))
            assertFalse(HandshakeGate.hasRequiredFields(kind, "", "key"))
            assertFalse(HandshakeGate.hasRequiredFields(kind, "peer", null))
            assertFalse(HandshakeGate.hasRequiredFields(kind, "peer", ""))
        }
        assertTrue(HandshakeGate.hasRequiredFields("pairing.confirm", null, null))
    }

    @Test
    fun otherKindsAreNotGated() {
        assertEquals(Verdict.ACCEPT, verdict("clipboard.update", PeerSessionPhase.CONNECTED))
    }

    @Test
    fun aSideWaitingForThePeersConfirmGivesItTheVerificationTime() {
        val created = 1_000L
        val confirmedAt = 3_000L
        fun expired(now: Long) = HandshakeGate.expiredDeadline(
            PeerSessionPhase.CONNECTING, created, 0L, now, handshakeTimeoutMillis = 30_000,
            verificationTimeoutMillis = 120_000, awaitingPeerSinceMillis = confirmedAt,
        )
        assertNull("not the 30 s handshake time", expired(created + 31_000))
        assertNull(expired(confirmedAt + 120_000))
        assertEquals(HandshakeGate.Deadline.HANDSHAKE, expired(confirmedAt + 120_001))
    }
}
