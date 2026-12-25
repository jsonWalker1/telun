package dev.bridgey.android

import dev.bridgey.android.AttentionReports.Reason
import dev.bridgey.android.AttentionReports.Result
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Phase 2 reports (AttentionReports.kt; spec 6.1 R-E4..R-E11, 3.6, OD-1: TE-*, TCH-*). */
class AttentionReportsTest {
    private val mac = "mac-a"
    private val e1 = "00000000000000a1"
    private val e2 = "00000000000000a2"
    private var counter = 0
    private val challenges = { "%016x".format(++counter) }

    private fun report(e: String = e1, n: Long = 1, st: MacState = MacState.UNLOCKED, claim: ClaimKind? = null, ch: String? = null) =
        AttentionReport(e, n, st, claim, ch)

    private fun json(vararg pairs: Pair<String, Any>) = JSONObject().apply { pairs.forEach { (k, v) -> put(k, v) } }
    private fun valid() = json("v" to 1, "k" to "attention.report", "e" to e1, "n" to 5, "st" to "unlocked")

    // A4: the schema is exact

    @Test fun aValidReportParses() {
        assertEquals(AttentionReport(e1, 5, MacState.UNLOCKED, null, null), parseAttentionReport(valid()))
        val claim = valid().put("c", "strong").put("ch", "00000000000000ff")
        assertEquals(ClaimKind.STRONG, parseAttentionReport(claim)?.claim)
    }

    @Test fun aReportWithAWrongShapeIsRejected() {
        assertNull("unknown field", parseAttentionReport(valid().put("t", 1)))
        assertNull("old time field", parseAttentionReport(valid().put("a", 3)))
        assertNull("wrong version", parseAttentionReport(valid().put("v", 2)))
        assertNull("wrong k", parseAttentionReport(valid().put("k", "attention.state")))
        assertNull("short epoch", parseAttentionReport(valid().put("e", "abc")))
        assertNull("upper case epoch", parseAttentionReport(valid().put("e", "00000000000000A1")))
        assertNull("n zero", parseAttentionReport(valid().put("n", 0)))
        assertNull("n string", parseAttentionReport(valid().put("n", "5")))
        assertNull("n too big", parseAttentionReport(valid().put("n", 1L shl 53)))
        assertNull("bad state", parseAttentionReport(valid().put("st", "asleep")))
        assertNull("bad claim", parseAttentionReport(valid().put("c", "weak")))
        assertNull("challenge without a claim", parseAttentionReport(valid().put("ch", "00000000000000ff")))
        assertNull("bad challenge", parseAttentionReport(valid().put("c", "input").put("ch", "zz")))
    }

    // R-E6: the ledger

    @Test fun aFirstReportAdoptsItsEpochAndSetsTheState() {
        val reports = AttentionReports()
        assertEquals(MacState.UNKNOWN, reports.state(mac))
        assertEquals(Result.Accepted(MacState.LOCKED), reports.accept(mac, report(st = MacState.LOCKED), 0, challenges))
        assertEquals(MacState.LOCKED, reports.state(mac))
        assertTrue(reports.hasReported(mac))
    }

    @Test fun aDuplicateOrAnOlderSequenceIsDroppedWholeEvenWithAnotherState() { // TE: dup, stale_n, R-E8
        val reports = AttentionReports()
        reports.accept(mac, report(n = 5), 0, challenges)
        assertEquals(Result.Dropped(Reason.DUPLICATE), reports.accept(mac, report(n = 5, st = MacState.AWAY), 1, challenges))
        assertEquals(Result.Dropped(Reason.STALE_N), reports.accept(mac, report(n = 4, st = MacState.AWAY), 2, challenges))
        assertEquals("the older report's state did not apply", MacState.UNLOCKED, reports.state(mac))
        assertTrue(reports.accept(mac, report(n = 9, st = MacState.AWAY), 3, challenges) is Result.Accepted) // gaps are fine
    }

    @Test fun aNewEpochIsAdoptedAndTheOldOneIsRetired() {
        val reports = AttentionReports()
        reports.accept(mac, report(e1, 10), 0, challenges)
        assertTrue(reports.accept(mac, report(e2, 1), 1, challenges) is Result.Accepted)
        assertEquals("the retired epoch stays dead", Result.Dropped(Reason.RETIRED_EPOCH), reports.accept(mac, report(e1, 11), 2, challenges))
    }

    @Test fun aNewEpochWithAClaimIsDropped() {
        val reports = AttentionReports()
        reports.accept(mac, report(e1, 1), 0, challenges)
        assertEquals(Result.Dropped(Reason.NEW_EPOCH_CLAIM), reports.accept(mac, report(e2, 1, claim = ClaimKind.STRONG), 1, challenges))
        assertTrue("the dropped claim adopted nothing: the old epoch is still current", reports.accept(mac, report(e1, 2), 2, challenges) is Result.Accepted)
    }

    @Test fun onlyTheLastEightRetiredEpochsAreRemembered() {
        val reports = AttentionReports(adoptionsPerWindow = 100)
        fun epoch(i: Int) = "%016x".format(i)
        for (i in 1..10) reports.accept(mac, report(epoch(i), 1), i.toLong(), challenges)
        assertEquals(Result.Dropped(Reason.RETIRED_EPOCH), reports.accept(mac, report(epoch(9), 2), 20, challenges))
        assertTrue("the oldest retired epoch fell out, so it counts as new", reports.accept(mac, report(epoch(1), 2), 21, challenges) is Result.Accepted)
    }

    @Test fun theFifthAdoptionInTenMinutesIsRefusedAndTheStateBecomesUnknown() { // R-E9, F5
        val reports = AttentionReports()
        fun epoch(i: Int) = "%016x".format(i)
        for (i in 1..4) assertTrue(reports.accept(mac, report(epoch(i), 1, MacState.UNLOCKED), i * 1_000L, challenges) is Result.Accepted)
        assertEquals(Result.Dropped(Reason.ADOPT_LIMIT), reports.accept(mac, report(epoch(5), 1), 5_000, challenges))
        assertEquals(MacState.UNKNOWN, reports.state(mac))
        assertTrue("after the window", reports.accept(mac, report(epoch(5), 1), 10 * 60_000L + 1_000, challenges) is Result.Accepted)
    }

    @Test fun theLedgerIsPerMacAndForgetClearsIt() {
        val reports = AttentionReports()
        reports.accept("mac-a", report(n = 7), 0, challenges)
        assertTrue(reports.accept("mac-b", report(n = 1), 0, challenges) is Result.Accepted)
        reports.forget("mac-a")
        assertEquals(MacState.UNKNOWN, reports.state("mac-a"))
        assertFalse(reports.hasReported("mac-a"))
        assertTrue("a replay of the old report is a first report again, as after any Forget", reports.accept("mac-a", report(n = 7), 1, challenges) is Result.Accepted)
    }

    // OD-1: the claim goes through a challenge

    private fun intent(n: Long, claim: ClaimKind = ClaimKind.STRONG) = report(n = n, claim = claim)

    @Test fun aClaimIntentGetsAChallengeAndNeverSwitchesByItself() { // TCH-1
        val reports = AttentionReports()
        reports.accept(mac, report(n = 1), 0, challenges)
        val result = reports.accept(mac, intent(2), 10_000, challenges)
        assertTrue(result is Result.Challenge)
    }

    @Test fun theAnsweredChallengeBecomesAClaim() {
        val reports = AttentionReports()
        reports.accept(mac, report(n = 1), 0, challenges)
        val ch = (reports.accept(mac, intent(2, ClaimKind.INPUT), 10_000, challenges) as Result.Challenge).challenge
        assertEquals(Result.Claim(ClaimKind.INPUT, MacState.UNLOCKED),
            reports.accept(mac, report(n = 3, claim = ClaimKind.INPUT, ch = ch), 10_150, challenges))
    }

    @Test fun aChallengeIsOneTimeOnly() { // TCH-2
        val reports = AttentionReports()
        reports.accept(mac, report(n = 1), 0, challenges)
        val ch = (reports.accept(mac, intent(2), 10_000, challenges) as Result.Challenge).challenge
        assertTrue(reports.accept(mac, report(n = 3, claim = ClaimKind.STRONG, ch = ch), 10_100, challenges) is Result.Claim)
        assertEquals(Result.Dropped(Reason.CHALLENGE_INVALID), reports.accept(mac, report(n = 4, claim = ClaimKind.STRONG, ch = ch), 10_200, challenges))
    }

    @Test fun aClaimAfterTheTtlIsDroppedAndDoesNotMoveTheLedger() { // TCH-3, TE-20
        val reports = AttentionReports()
        reports.accept(mac, report(n = 1), 0, challenges)
        val ch = (reports.accept(mac, intent(2), 10_000, challenges) as Result.Challenge).challenge
        val late = 10_000 + AttentionReports.CHALLENGE_TTL_MS + 1
        assertEquals(Result.Dropped(Reason.CHALLENGE_INVALID), reports.accept(mac, report(n = 3, claim = ClaimKind.STRONG, ch = ch), late, challenges))
        assertTrue("the same n is still free", reports.accept(mac, report(n = 3), late + 1, challenges) is Result.Accepted)
    }

    @Test fun aClaimWithAnotherMacsOrAGuessedChallengeIsDropped() { // TCH-4
        val reports = AttentionReports()
        reports.accept("mac-a", report(n = 1), 0, challenges)
        reports.accept("mac-b", report(n = 1), 0, challenges)
        val chA = (reports.accept("mac-a", intent(2), 10_000, challenges) as Result.Challenge).challenge
        assertEquals(Result.Dropped(Reason.CHALLENGE_INVALID),
            reports.accept("mac-b", report(n = 2, claim = ClaimKind.STRONG, ch = chA), 10_100, challenges))
        assertEquals("another Mac's try does not spend mac-a's challenge", Result.Claim(ClaimKind.STRONG, MacState.UNLOCKED),
            reports.accept("mac-a", report(n = 3, claim = ClaimKind.STRONG, ch = chA), 10_200, challenges))
    }

    @Test fun aWrongAnswerSpendsTheChallenge() {
        val reports = AttentionReports()
        reports.accept(mac, report(n = 1), 0, challenges)
        val ch = (reports.accept(mac, intent(2), 10_000, challenges) as Result.Challenge).challenge
        assertEquals(Result.Dropped(Reason.CHALLENGE_INVALID), reports.accept(mac, report(n = 3, claim = ClaimKind.STRONG, ch = "ffffffffffffffff"), 10_100, challenges))
        assertEquals("the right answer is too late now", Result.Dropped(Reason.CHALLENGE_INVALID),
            reports.accept(mac, report(n = 4, claim = ClaimKind.STRONG, ch = ch), 10_200, challenges))
    }

    @Test fun challengesAreIssuedAtMostOncePerSecondPerMac() {
        val reports = AttentionReports()
        reports.accept(mac, report(n = 1), 0, challenges)
        assertTrue(reports.accept(mac, intent(2), 10_000, challenges) is Result.Challenge)
        assertEquals(Result.Dropped(Reason.CHALLENGE_RATE), reports.accept(mac, intent(3), 10_500, challenges))
        assertTrue(reports.accept(mac, intent(4), 11_000, challenges) is Result.Challenge)
    }

    @Test fun aNewerChallengeReplacesTheOlderOne() {
        val reports = AttentionReports()
        reports.accept(mac, report(n = 1), 0, challenges)
        val first = (reports.accept(mac, intent(2), 10_000, challenges) as Result.Challenge).challenge
        val second = (reports.accept(mac, intent(3), 11_000, challenges) as Result.Challenge).challenge
        assertEquals(Result.Dropped(Reason.CHALLENGE_INVALID), reports.accept(mac, report(n = 4, claim = ClaimKind.STRONG, ch = first), 11_100, challenges))
        assertTrue(second != first)
    }

    @Test fun aClaimOfALockedMacIsAContradictionAtTheIntentAndAtTheAnswer() { // 3.6
        val reports = AttentionReports()
        reports.accept(mac, report(n = 1), 0, challenges)
        assertEquals(Result.Dropped(Reason.CLAIM_NOT_UNLOCKED), reports.accept(mac, report(n = 2, st = MacState.LOCKED, claim = ClaimKind.STRONG), 10_000, challenges))
        val ch = (reports.accept(mac, intent(3), 10_100, challenges) as Result.Challenge).challenge
        assertEquals(Result.Dropped(Reason.CLAIM_NOT_UNLOCKED), reports.accept(mac, report(n = 4, st = MacState.AWAY, claim = ClaimKind.STRONG, ch = ch), 10_200, challenges))
    }

    @Test fun aChallengeInFlightIsGoneAfterDropChallengeOrForget() { // AC: TCH-8, after Forget no challenge remains
        val reports = AttentionReports()
        reports.accept(mac, report(n = 1), 0, challenges)
        val ch = (reports.accept(mac, intent(2), 10_000, challenges) as Result.Challenge).challenge
        reports.dropChallenge(mac)
        assertEquals(Result.Dropped(Reason.CHALLENGE_INVALID), reports.accept(mac, report(n = 3, claim = ClaimKind.STRONG, ch = ch), 10_100, challenges))
        val ch2 = (reports.accept(mac, intent(4), 11_500, challenges) as Result.Challenge).challenge
        reports.forget(mac)
        assertEquals("a forgotten Mac starts from nothing", Result.Dropped(Reason.NEW_EPOCH_CLAIM), reports.accept(mac, report(n = 5, claim = ClaimKind.STRONG, ch = ch2), 11_600, challenges))
    }

    @Test fun diagnosticsCountReasonsAndNothingElse() {
        val reports = AttentionReports()
        reports.accept(mac, report(n = 2, st = MacState.AWAY), 0, challenges)
        reports.accept(mac, report(n = 2), 1, challenges)
        val counts = reports.counts()
        assertEquals(1, counts["dropped_duplicate"])
        assertEquals(1, counts["accepted"])
        assertTrue(counts.keys.none { it.contains("away") || it.contains(e1) })
    }
}
