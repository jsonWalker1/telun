package dev.bridgey.android

import dev.bridgey.android.SecurityVersionPolicy.Plan
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Security v2 §7: version negotiation and downgrade resistance (pure policy, not wired yet). */
class SecurityVersionPolicyTest {
    private val p = SecurityVersionPolicy
    private val both = setOf(1, 2)

    @Test
    fun todaysBuildStaysOnV1() {
        assertEquals(Plan.V1_ONLY, p.plan(setOf(1), trusted = true, peerMinVersion = null, allowV1FirstPairing = true))
        assertEquals(Plan.V1_ONLY, p.plan(setOf(1), trusted = false, peerMinVersion = null, allowV1FirstPairing = true))
    }

    @Test
    fun existingTrustedPeerTriesV2FirstAndKeepsItsPin() {
        // v1 -> v2: a peer trusted under v1 (no recorded minimum) may still fall back during the window.
        assertEquals(Plan.V2_THEN_V1_FALLBACK, p.plan(both, trusted = true, peerMinVersion = null, allowV1FirstPairing = false))
        assertEquals(Plan.V2_THEN_V1_FALLBACK, p.plan(both, trusted = true, peerMinVersion = 1, allowV1FirstPairing = false))
    }

    @Test
    fun peerThatProvedV2IsNeverDowngraded() {
        // v2 -> v1 downgrade attempt: once recorded, v1 is never planned for that peer again.
        assertEquals(Plan.V2_ONLY, p.plan(both, trusted = true, peerMinVersion = 2, allowV1FirstPairing = true))
        // A rolled-back build cannot satisfy the recorded minimum: refuse, never quietly run v1.
        assertEquals(Plan.REFUSE, p.plan(setOf(1), trusted = true, peerMinVersion = 2, allowV1FirstPairing = true))
    }

    @Test
    fun firstPairingFallsBackToV1OnlyWhenExplicitlyAllowed() {
        assertEquals(Plan.V2_ONLY, p.plan(both, trusted = false, peerMinVersion = null, allowV1FirstPairing = false))
        assertEquals(Plan.V2_THEN_V1_FALLBACK, p.plan(both, trusted = false, peerMinVersion = null, allowV1FirstPairing = true))
        assertEquals(Plan.V2_ONLY, p.plan(setOf(2), trusted = true, peerMinVersion = null, allowV1FirstPairing = true))
        assertEquals(Plan.REFUSE, p.plan(emptySet(), trusted = true, peerMinVersion = null, allowV1FirstPairing = true))
    }

    @Test
    fun selectionIsTheHighestCommonVersionAndUnknownVersionsAreIgnored() {
        assertEquals(2, p.select(both, setOf(1, 2)))
        assertEquals(1, p.select(both, setOf(1)))
        assertEquals(2, p.select(both, setOf(2, 3, 99)))
        assertNull("unknown versions only: refuse", p.select(both, setOf(3, 7)))
        assertNull(p.select(both, emptySet()))
    }

    @Test
    fun forgedLowerSelectionIsADowngrade() {
        // Malicious version stripping: both signed lists contain 2, a selection of 1 fails.
        assertFalse(p.verifySelection(1, both, both))
        assertTrue(p.verifySelection(2, both, both))
        assertTrue(p.verifySelection(1, both, setOf(1)))
        assertFalse(p.verifySelection(3, both, setOf(1, 2, 3)))
    }

    @Test
    fun onlyAnAuthenticatedSessionRecordsCapabilityAndTheMinimumNeverDecreases() {
        // Unauthenticated claims change nothing.
        assertNull(p.updatedMinVersion(current = null, authenticated = false, negotiated = 2, peerSupportsV2 = true))
        assertEquals(2, p.updatedMinVersion(current = 2, authenticated = false, negotiated = 1, peerSupportsV2 = false))
        // An authenticated v1 session with the peer's encrypted "I support v2" records 2 at once.
        assertEquals(2, p.updatedMinVersion(current = null, authenticated = true, negotiated = 1, peerSupportsV2 = true))
        assertEquals(1, p.updatedMinVersion(current = null, authenticated = true, negotiated = 1, peerSupportsV2 = false))
        assertEquals(2, p.updatedMinVersion(current = 1, authenticated = true, negotiated = 2, peerSupportsV2 = false))
        // Never decreases.
        assertEquals(2, p.updatedMinVersion(current = 2, authenticated = true, negotiated = 1, peerSupportsV2 = false))
    }
}
