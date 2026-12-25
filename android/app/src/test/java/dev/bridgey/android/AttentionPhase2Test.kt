package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Multi-Mac attention, Phase 2 tracker rules (Attention.kt; spec R-C1..R-C6, R-F1, R-M1, R-T1, R-T2, T-2..T-11). */
class AttentionPhase2Test {
    private val a = "mac-a"
    private val b = "mac-b"
    private val c = "mac-c"
    private val quiet = AttentionTracker.HOLDER_QUIET_MS
    private val renew = AttentionTracker.HOLDER_RENEW_MS
    private val dwell = AttentionTracker.DWELL_MS
    private val window = AttentionTracker.CLAIM_WINDOW_MS

    private fun mac(id: String, order: Int, state: MacState = MacState.UNLOCKED, tcp: Boolean = true) =
        AttentionCandidate(id, tcp = tcp, ble = !tcp, order = order, state = state)

    private fun both(stateA: MacState = MacState.UNLOCKED, stateB: MacState = MacState.UNLOCKED) =
        listOf(mac(a, 1, stateA), mac(b, 2, stateB))

    /** [id] holds attention since [now]. */
    private fun holding(id: String, candidates: List<AttentionCandidate> = both(), now: Long = 0) =
        AttentionTracker().apply { evaluate(candidates.sortedBy { it.deviceId != id }, now) }

    // R-F1: fallback order

    @Test fun fallbackPrefersUnlockedThenUnknownThenLocked() {
        val t = AttentionTracker()
        val list = listOf(mac(a, 1, MacState.LOCKED), mac(b, 2, MacState.UNKNOWN), mac(c, 3, MacState.UNLOCKED))
        assertEquals(c, t.evaluate(list, 0).target)
        assertEquals(b, AttentionTracker().evaluate(listOf(mac(a, 1, MacState.LOCKED), mac(b, 2, MacState.UNKNOWN)), 0).target)
        assertEquals(a, AttentionTracker().evaluate(listOf(mac(a, 1, MacState.LOCKED)), 0).target)
    }

    @Test fun fallbackPrefersTheFreshestValidClaimBeforeTransport() {
        val t = AttentionTracker()
        t.evaluate(listOf(mac(c, 9)), 0) // c holds
        val list = listOf(mac(a, 1), mac(b, 2, tcp = false), mac(c, 9))
        t.claim(b, list, 1_000, ClaimKind.INPUT) // refused (dwell), but a valid claim: b is the freshest
        assertEquals(c, t.target)
        // c is gone: b (claimed) beats a (TCP, earlier order) because the claim comes before the transport
        assertEquals(b, t.evaluate(listOf(mac(a, 1), mac(b, 2, tcp = false)), 2_000).target)
    }

    @Test fun insideTheUnknownClassTcpComesBeforeTheClaim() {
        val t = AttentionTracker()
        t.evaluate(listOf(mac(c, 9, MacState.UNKNOWN)), 0)
        val list = listOf(mac(a, 1, MacState.UNKNOWN), mac(b, 2, MacState.UNKNOWN, tcp = false), mac(c, 9, MacState.UNKNOWN))
        t.claim(b, list, 1_000, ClaimKind.INPUT)
        assertEquals(a, t.evaluate(listOf(mac(a, 1, MacState.UNKNOWN), mac(b, 2, MacState.UNKNOWN, tcp = false)), 2_000).target)
    }

    @Test fun anAwayMacIsNeverChosenAsTheHolder() {
        assertNull(AttentionTracker().evaluate(listOf(mac(a, 1, MacState.AWAY)), 0).target)
        assertEquals(b, AttentionTracker().evaluate(both(stateA = MacState.AWAY), 0).target)
    }

    // T-2 .. T-4

    @Test fun theHolderReportingAwayMovesAttentionAtOnceWithoutGrace() {
        val t = holding(a)
        val step = t.evaluate(both(stateA = MacState.AWAY), 1_000)
        assertEquals(b, step.target)
        assertNull(step.recheckAtMs)
    }

    @Test fun anOngoingCallIsNeverMovedByAway() {
        val t = holding(a)
        t.setCallLock(CallLock(a, ongoing = true))
        assertEquals(a, t.evaluate(both(stateA = MacState.AWAY), 1_000).target)
    }

    @Test fun aRingingCallMovesWithAway() {
        val t = holding(a)
        t.setCallLock(CallLock(a, ongoing = false))
        assertEquals(b, t.evaluate(both(stateA = MacState.AWAY), 1_000).target)
    }

    @Test fun anOngoingCallKeepsTheHolderAfterTheGrace() {
        val t = holding(a)
        t.setCallLock(CallLock(a, ongoing = true))
        val lost = listOf(AttentionCandidate(a, tcp = false, ble = false), mac(b, 2))
        t.evaluate(lost, 1_000)
        assertEquals(a, t.evaluate(lost, 1_000 + AttentionTracker.LOSS_GRACE_MS + 1).target)
    }

    // Claim validity and the call lock

    @Test fun aClaimFromALockedOrAwayMacIsInvalid() {
        val t = holding(a)
        assertFalse(t.claim(b, both(stateB = MacState.LOCKED), 100_000))
        assertFalse(t.claim(b, both(stateB = MacState.AWAY), 100_000))
        assertEquals(a, t.target)
    }

    @Test fun aClaimWhileACallFreezesTheHolderIsDropped() {
        val t = holding(a)
        t.setCallLock(CallLock(a, ongoing = false))
        assertFalse(t.claim(b, both(), 100_000))
        t.setCallLock(null)
        assertTrue("not queued, a new claim works", t.claim(b, both(), 100_001))
    }

    // R-C6, T2 for strong only (TX-1)

    @Test fun theHolderRenewsTheQuietWindowAtMostOncePerRenewInterval() {
        val t = holding(a)
        assertFalse(t.claim(a, both(), 100_000)) // renews (first)
        assertFalse(t.claim(a, both(), 100_000 + renew - 9_000)) // 21 s later: does not renew
        // 10 s after the first claim a rival gets through even though the holder kept claiming
        assertTrue(t.claim(b, both(), 100_000 + quiet))
    }

    @Test fun aHolderSpammingEveryNineSecondsDoesNotLockOutARival() {
        val t = holding(a)
        var now = 100_000L
        repeat(10) { t.claim(a, both(), now); now += 9_000 }
        // within 30 s of the last renewal the window is open for a strong claim
        assertTrue("rival strong claim must pass in the open part of the window", t.claim(b, both(), now + 11_000))
    }

    @Test fun theQuietWindowDoesNotApplyToInputClaims() {
        val t = holding(a)
        t.claim(a, both(), 100_000)
        assertFalse("dwell still applies after a change of holder", AttentionTracker().apply {
            evaluate(both(), 99_000); claim(a, both(), 100_000)
        }.claim(b, both(), 101_000, ClaimKind.INPUT))
        assertTrue(t.claim(b, both(), 100_001, ClaimKind.INPUT)) // holder since t=0: dwell passed, T2 ignored
    }

    // T4 dwell

    @Test fun anInputClaimWaitsForTheDwellAfterEveryChangeOfHolder() {
        val t = holding(a, now = 1_000)
        assertFalse(t.claim(b, both(), 1_000 + dwell - 1, ClaimKind.INPUT))
        assertTrue(t.claim(b, both(), 1_000 + dwell, ClaimKind.INPUT))
    }

    @Test fun aStrongClaimIgnoresTheDwell() {
        val t = holding(a, now = 1_000)
        assertTrue(t.claim(b, both(), 1_000 + quiet, ClaimKind.STRONG))
    }

    @Test fun aFallbackStartsTheDwellToo() {
        val t = holding(a, now = 0)
        t.evaluate(listOf(mac(b, 2)), 50_000) // a left, b holds by fallback
        assertFalse(t.claim(a, both(), 50_000 + dwell - 1, ClaimKind.INPUT))
        assertTrue(t.claim(a, both(), 50_000 + dwell, ClaimKind.INPUT))
    }

    // R-C5 limits and the aggregate cap (TX-4)

    @Test fun strongAndInputTogetherAreCappedAtSixPerWindow() {
        val t = AttentionTracker(claimWindowMs = Long.MAX_VALUE / 4)
        t.evaluate(listOf(mac(a, 1)), 0)
        var now = 0L
        var taken = 0
        repeat(20) {
            now += dwell + quiet
            // alternate strong (limit 3) and input (limit 6): the total cap of 6 stops it before 3 + 6 = 9
            val kind = if (it % 2 == 0) ClaimKind.STRONG else ClaimKind.INPUT
            if (t.claim(b, both(), now, kind)) taken++
            now += dwell + quiet
            t.evaluate(listOf(mac(a, 1)), now) // b leaves, a holds again
            t.evaluate(both(), now)
        }
        assertEquals(AttentionTracker.TOTAL_SWITCHES_PER_WINDOW, taken)
    }

    @Test fun strongLimitIsThreePerWindowPerMac() {
        val t = holding(a)
        var now = 100_000L
        var strongSwitches = 0
        repeat(6) {
            now += quiet
            if (t.claim(b, both(), now)) strongSwitches++
            now += quiet
            t.evaluate(listOf(mac(a, 1)), now) // b leaves, a holds again
            t.evaluate(both(), now)
        }
        assertEquals(AttentionTracker.CLAIM_SWITCHES_PER_WINDOW, strongSwitches)
        assertTrue("window passes", t.claim(b, both(), now + window))
    }

    @Test fun anInputClaimsOwnLimitIsSixPerWindow() {
        val t = AttentionTracker(claimWindowMs = Long.MAX_VALUE / 4, totalSwitchesPerWindow = 100)
        t.evaluate(listOf(mac(a, 1)), 0)
        var now = 0L
        var taken = 0
        repeat(10) {
            now += dwell + quiet
            if (t.claim(b, both(), now, ClaimKind.INPUT)) taken++
            now += dwell + quiet
            t.evaluate(listOf(mac(a, 1)), now)
            t.evaluate(both(), now)
        }
        assertEquals(AttentionTracker.INPUT_SWITCHES_PER_WINDOW, taken)
    }

    // R-M1 manual choice (TX-2, TX-11)

    @Test fun aManualChoiceOverridesDwellQuietWindowAndLimits() {
        val t = holding(a, now = 1_000)
        t.claim(a, both(), 1_500)
        assertTrue(t.chooseManually(b, both(), 2_000))
        assertEquals(b, t.target)
        assertTrue(t.manual)
        // not counted toward the claim limits: b can still claim three times after leaving
        var now = 3_000L
        var taken = 0
        repeat(5) {
            now += dwell + quiet
            t.chooseManually(a, both(), now)
            now += dwell + quiet
            if (t.claim(b, both(), now)) taken++
        }
        assertEquals(AttentionTracker.CLAIM_SWITCHES_PER_WINDOW, taken)
    }

    @Test fun aManualChoiceIsProtectedFromAStrongClaimForTheDwell() {
        val t = holding(a, now = 1_000)
        assertTrue(t.chooseManually(b, both(), 5_000))
        assertFalse(t.claim(a, both(), 5_000 + dwell - 1, ClaimKind.STRONG))
        assertEquals(b, t.target)
        assertTrue(t.claim(a, both(), 5_000 + dwell + quiet, ClaimKind.STRONG))
    }

    @Test fun aManualChoiceNeedsAnEligibleMacAndNoCall() {
        val t = holding(a)
        assertFalse(t.chooseManually(b, both(stateB = MacState.AWAY), 1_000))
        assertFalse(t.chooseManually(c, both(), 1_000))
        t.setCallLock(CallLock(a, ongoing = false))
        assertFalse(t.chooseManually(b, both(), 1_000))
        assertEquals(a, t.target)
    }

    @Test fun anotherChangeOfHolderEndsTheManualFlag() {
        val t = holding(a)
        t.chooseManually(b, both(), 1_000)
        assertTrue(t.manual)
        t.evaluate(listOf(mac(a, 1)), 2_000) // b lost: fallback to a
        assertFalse(t.manual)
        assertEquals(a, t.target)
        t.chooseManually(a, both(), 3_000)
        t.forget(a)
        assertFalse(t.manual)
    }

    // R-T1 / R-T2: automatic switching off (TX-3, TX-10, TX-14)

    @Test fun withAutomaticSwitchingOffNoClaimMovesAttentionAndNoneIsRecorded() {
        val t = holding(a)
        t.setAutoSwitching(false, 1_000)
        assertFalse(t.claim(b, both(), 200_000))
        assertFalse(t.claim(b, both(), 200_000, ClaimKind.INPUT))
        assertEquals(a, t.target)
        // the claim must not decide the fallback: a leaves, b and c are equal but for transport/order
        val after = listOf(mac(b, 5, tcp = true), mac(c, 3, tcp = true))
        assertEquals(c, t.evaluate(after, 300_000).target)
    }

    @Test fun withAutomaticSwitchingOffFallbackAndManualChoiceStillWork() {
        val t = holding(a)
        t.setAutoSwitching(false, 0)
        assertEquals(b, t.evaluate(both(stateA = MacState.AWAY), 1_000).target)
        assertTrue(t.chooseManually(a, both(), 2_000))
    }

    @Test fun turningAutomaticSwitchingBackOnProtectsTheHolderAndKeepsTheCounters() {
        val t = holding(a)
        t.setAutoSwitching(false, 1_000)
        t.setAutoSwitching(true, 10_000)
        assertFalse("dwell applies again", t.claim(b, both(), 10_000 + quiet, ClaimKind.INPUT))
        assertFalse("and so does the protection for strong", t.claim(b, both(), 10_000 + dwell - 1, ClaimKind.STRONG))
        assertTrue(t.claim(b, both(), 10_000 + dwell + quiet, ClaimKind.STRONG))
    }

    @Test fun switchingOffAndOnDoesNotResetTheCounters() {
        val t = holding(a)
        var now = 100_000L
        var taken = 0
        repeat(3) {
            now += quiet
            if (t.claim(b, both(), now)) taken++
            now += quiet
            t.evaluate(listOf(mac(a, 1)), now); t.evaluate(both(), now)
        }
        assertEquals(3, taken)
        t.setAutoSwitching(false, now); now += 1_000; t.setAutoSwitching(true, now)
        now += dwell + quiet
        assertFalse("still the same window: strong limit of 3 holds", t.claim(b, both(), now))
    }

    // Forget

    @Test fun forgetClearsTheHistoryOfThatMacAndItsHolderRole() {
        val t = holding(a)
        var now = 100_000L
        repeat(3) { // b uses up its strong switches
            now += quiet
            t.claim(b, both(), now)
            now += quiet
            t.evaluate(listOf(mac(a, 1)), now); t.evaluate(both(), now)
        }
        assertFalse("limit reached", t.claim(b, both(), now + quiet))
        t.forget(b)
        assertTrue("history gone after Forget", t.claim(b, both(), now + 2 * quiet))
        t.forget(b)
        assertEquals(null, t.target)
    }

    // OD-29 / security review S-2, S-7: "Send alerts here" from a Mac

    @Test fun aMacRequestMovesAttentionWithoutTheUsersChoiceLabelOrTheLimits() {
        val t = holding(a)
        assertTrue(t.switchOnRequest(b, both(), 100_000))
        assertEquals(b, t.target)
        assertFalse("not chosen by the user", t.manual)
    }

    @Test fun aMacRequestIsIgnoredWhileAutomaticSwitchingIsOff() {
        val t = holding(a)
        t.setAutoSwitching(false, 0)
        assertFalse(t.switchOnRequest(b, both(), 100_000))
        assertEquals(a, t.target)
    }

    @Test fun aMacRequestNeverOverridesTheUsersChoiceDuringItsProtection() {
        val t = holding(a)
        assertTrue(t.chooseManually(a, both(), 100_000))
        assertFalse(t.switchOnRequest(b, both(), 100_001))
        assertEquals(a, t.target)
    }

    @Test fun aMacRequestNeedsAnUnlockedEligibleMacOutsideACallThatIsNotTheHolder() {
        val t = holding(a)
        assertFalse("locked", t.switchOnRequest(b, both(stateB = MacState.LOCKED), 100_000))
        assertFalse("away", t.switchOnRequest(b, both(stateB = MacState.AWAY), 100_000))
        assertFalse("the holder", t.switchOnRequest(a, both(), 100_000))
        t.setCallLock(CallLock(a, ongoing = false))
        assertFalse("a call", t.switchOnRequest(b, both(), 100_000))
        assertEquals(a, t.target)
    }
}
