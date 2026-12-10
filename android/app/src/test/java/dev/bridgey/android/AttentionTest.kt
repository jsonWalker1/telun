package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Multi-Mac attention, Phase 1 (Attention.kt). */
class AttentionTest {
    private val a = "mac-a"
    private val b = "mac-b"
    private val grace = AttentionTracker.LOSS_GRACE_MS

    private fun tcp(id: String, order: Int) = AttentionCandidate(id, tcp = true, ble = false, order = order)
    private fun ble(id: String) = AttentionCandidate(id, tcp = false, ble = true)
    private fun away(id: String) = AttentionCandidate(id, tcp = false, ble = false)

    /** A tracker whose attention Mac is [id], chosen as the only reachable Mac. */
    private fun holding(id: String, now: Long = 0): AttentionTracker =
        AttentionTracker().apply { evaluate(listOf(tcp(id, 1)), now) }

    // Target selection

    @Test fun aMacWithASessionWinsOverOneReachableOnlyOverBluetooth() {
        assertEquals(a, AttentionTracker().evaluate(listOf(tcp(a, 2), ble(b)), 0).target)
        assertEquals(b, AttentionTracker().evaluate(listOf(ble(a), tcp(b, 2)), 0).target)
    }

    @Test fun twoSessionsChooseTheEarliestConnectedThenTheDeviceId() {
        assertEquals(b, AttentionTracker().evaluate(listOf(tcp(a, 2), tcp(b, 1)), 0).target)
        assertEquals(a, AttentionTracker().evaluate(listOf(ble(b), ble(a)), 0).target)
    }

    @Test fun noReachableCandidateMeansNoTarget() {
        assertNull(AttentionTracker().evaluate(emptyList(), 0).target)
        assertNull(AttentionTracker().evaluate(listOf(away(a)), 0).target)
    }

    // Eligibility: a Mac that is no candidate (untrusted, alerts off, no capability) never holds attention

    @Test fun aMacThatStopsBeingACandidateLosesAttentionAtOnce() {
        val tracker = holding(a)
        val step = tracker.evaluate(listOf(tcp(b, 2)), 1) // a: alerts turned off or forgotten
        assertEquals(b, step.target)
        assertTrue(step.changed)
        assertNull("no grace for a Mac that may no longer hold attention", step.recheckAtMs)
    }

    @Test fun aClaimFromANonCandidateIsRefused() {
        val tracker = holding(a)
        assertFalse(tracker.claim(b, listOf(tcp(a, 1)), 60_000))
        assertEquals(a, tracker.target)
    }

    // A session that just started (HW 2026-11-30: a reconnect moved attention before features.update)

    @Test fun aSessionWhoseFeaturesHaveNotArrivedIsJudgedByTheLastSession() {
        assertEquals(tcp(a, 3).copy(ble = true), attentionCandidate(a, sessionOrder = 3, sessionOffers = null, lastSessionOffers = true, ble = true))
        assertNull(attentionCandidate(a, sessionOrder = 3, sessionOffers = null, lastSessionOffers = false, ble = true))
        assertNull("its session says no", attentionCandidate(a, sessionOrder = 3, sessionOffers = false, lastSessionOffers = true, ble = true))
        assertEquals(ble(a), attentionCandidate(a, sessionOrder = null, sessionOffers = null, lastSessionOffers = true, ble = true))
    }

    @Test fun aReconnectOfTheAttentionMacKeepsAttention() {
        val tracker = holding(a)
        val reconnecting = attentionCandidate(a, sessionOrder = 3, sessionOffers = null, lastSessionOffers = true, ble = true)!!
        val step = tracker.evaluate(listOf(reconnecting, tcp(b, 2)), 1_000)
        assertEquals(a, step.target)
        assertFalse(step.changed)
    }

    // Loss

    @Test fun losingOnlyTcpWhileBluetoothRemainsKeepsAttention() {
        val tracker = holding(a)
        val step = tracker.evaluate(listOf(ble(a), tcp(b, 2)), 1_000)
        assertEquals(a, step.target)
        assertFalse(step.changed)
        assertNull(step.recheckAtMs)
    }

    @Test fun losingBothTransportsKeepsAttentionForTheGraceThenFallsBack() {
        val tracker = holding(a)
        val during = tracker.evaluate(listOf(away(a), tcp(b, 2)), 1_000)
        assertEquals(a, during.target)
        assertEquals("recheck when the grace ends", 1_000 + grace, during.recheckAtMs)
        assertEquals(a, tracker.evaluate(listOf(away(a), tcp(b, 2)), 1_000 + grace - 1).target)
        val after = tracker.evaluate(listOf(away(a), tcp(b, 2)), 1_000 + grace)
        assertEquals(b, after.target)
        assertTrue(after.changed)
    }

    @Test fun afterTheGraceWithNoOtherMacThereIsNoTarget() {
        val tracker = holding(a)
        tracker.evaluate(listOf(away(a)), 0)
        assertNull(tracker.evaluate(listOf(away(a)), grace).target)
    }

    @Test fun comingBackWithinTheGraceKeepsAttentionAndStartsANewGraceNextTime() {
        val tracker = holding(a)
        tracker.evaluate(listOf(away(a), tcp(b, 2)), 1_000)
        assertEquals(a, tracker.evaluate(listOf(tcp(a, 3), tcp(b, 2)), 5_000).target)
        assertEquals(30_000 + grace, tracker.evaluate(listOf(away(a), tcp(b, 2)), 30_000).recheckAtMs)
    }

    // Reconnect never claims

    @Test fun aMacThatReconnectsDoesNotTakeAttentionBack() {
        val tracker = holding(a)
        tracker.evaluate(listOf(away(a), tcp(b, 2)), 0)
        assertEquals(b, tracker.evaluate(listOf(away(a), tcp(b, 2)), grace).target)
        // a wakes and reconnects first in order, with a session: still b.
        val back = tracker.evaluate(listOf(tcp(a, 1), tcp(b, 2)), grace + 5_000)
        assertEquals(b, back.target)
        assertFalse(back.changed)
    }

    @Test fun aNewMacConnectingDoesNotTakeAttention() {
        val tracker = holding(a)
        assertEquals(a, tracker.evaluate(listOf(tcp(a, 2), tcp(b, 1)), 1_000).target)
    }

    // Implicit activity

    @Test fun aUserActionOnAnotherMacMovesAttentionThere() {
        val tracker = holding(a)
        assertTrue(tracker.claim(b, listOf(tcp(a, 1), tcp(b, 2)), 1_000))
        assertEquals(b, tracker.target)
        assertEquals("and it stays when re-evaluated", b, tracker.evaluate(listOf(tcp(a, 1), tcp(b, 2)), 2_000).target)
    }

    @Test fun aUserActionOverBluetoothCountsAndOneWithNoRouteDoesNot() {
        val tracker = holding(a)
        assertFalse(tracker.claim(b, listOf(tcp(a, 1), away(b)), 1_000))
        assertTrue(tracker.claim(b, listOf(tcp(a, 1), ble(b)), 1_000))
    }

    @Test fun aClaimByTheAttentionMacChangesNothing() {
        val tracker = holding(a)
        assertFalse(tracker.claim(a, listOf(tcp(a, 1)), 1_000))
        assertEquals(a, tracker.target)
    }

    @Test fun aClaimWithNoAttentionMacTakesIt() {
        val tracker = AttentionTracker()
        assertTrue(tracker.claim(a, listOf(tcp(a, 1)), 0))
        assertEquals(a, tracker.target)
    }

    // Anti ping-pong (security review 2026-11-30, A2)

    @Test fun aClaimIsRefusedWhileTheAttentionMacItselfActedWithinTenSeconds() {
        val both = listOf(tcp(a, 1), tcp(b, 2))
        val tracker = holding(a)
        tracker.claim(a, both, 100_000)
        assertFalse(tracker.claim(b, both, 100_000 + AttentionTracker.HOLDER_QUIET_MS - 1))
        assertEquals(a, tracker.target)
        assertTrue(tracker.claim(b, both, 100_000 + AttentionTracker.HOLDER_QUIET_MS))
    }

    @Test fun oneMacTakesAttentionByClaimsAtMostThreeTimesInTenMinutes() {
        val both = listOf(tcp(a, 1), tcp(b, 2))
        val tracker = AttentionTracker()
        tracker.evaluate(both, 0)
        var now = 0L
        repeat(AttentionTracker.CLAIM_SWITCHES_PER_WINDOW) {
            now += 20_000
            assertTrue(tracker.claim(b, both, now))
            now += 20_000
            assertTrue(tracker.claim(a, both, now))
        }
        now += 20_000
        assertFalse("a fourth switch to b within the window", tracker.claim(b, both, now))
        assertEquals(a, tracker.target)
        assertTrue("after the window", tracker.claim(b, both, 20_000 + AttentionTracker.CLAIM_WINDOW_MS))
    }

    @Test fun forgetClearsTheTargetAndTheClaimHistory() {
        val both = listOf(tcp(a, 1), tcp(b, 2))
        val tracker = holding(a)
        tracker.claim(a, both, 1_000)
        tracker.forget(a)
        assertNull(tracker.target)
        assertTrue("a's last claim no longer blocks b", tracker.claim(b, listOf(tcp(b, 2)), 2_000))
    }
}
