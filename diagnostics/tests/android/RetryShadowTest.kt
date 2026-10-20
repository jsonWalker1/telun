package dev.bridgey.android

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class RetryShadowTest {
    private val l5 = RetryPolicyConfig(burstLimit = 5)
    private val l10 = RetryPolicyConfig(burstLimit = 10)
    private val mac = "ff185f1a-3937-46c7-af02-a48265daecbf"

    private fun steps(config: RetryPolicyConfig, inputs: List<RetryInput>, start: ShadowPeerState = ShadowPeerState(), atMs: Long = 0): ShadowPeerState =
        inputs.fold(start) { state, input -> ShadowRetryPolicy.step(config, state, input, atMs, 0.0).state }

    private fun failures(n: Int, cls: RetryFailureClass = RetryFailureClass.UNREACHABLE) =
        List(n) { listOf(RetryInput.AttemptStarted(RetryTrigger.BACKOFF), RetryInput.AttemptFailed(cls)) }.flatten()

    private class MemoryShadowStore(val values: MutableMap<String, String> = mutableMapOf(), var failing: Boolean = false) : ShadowStore {
        override fun all(): Map<String, String> { if (failing) error("store unavailable"); return values.toMap() }
        override fun save(key: String, value: String) { if (failing) error("disk full"); values[key] = value }
        override fun remove(key: String) { if (failing) error("disk full"); values.remove(key) }
    }

    private class Recorded(val event: String, val outcome: String)

    private var clock = 1_000_000L
    private val recorded = mutableListOf<Recorded>()
    private fun shadow(store: ShadowStore = MemoryShadowStore()) = RetryShadow(
        store = store,
        writes = DiagnosticWriteCounter(),
        diagnosticsTotal = { recorded.size.toLong() },
        record = { event, outcome, _, _ -> recorded += Recorded(event, outcome) },
        now = { clock },
        jitter = { 0.0 },
        mono = { clock },
    )

    // Pure policy

    @Test fun consecutiveFailuresDeferAfterTheBurstOfEachCandidate() {
        assertEquals(ShadowMode.BURST, steps(l5, failures(4)).mode)
        assertEquals(ShadowMode.DEFERRED, steps(l5, failures(5)).mode)
        assertEquals(ShadowMode.BURST, steps(l10, failures(9)).mode)
        assertEquals(ShadowMode.DEFERRED, steps(l10, failures(10)).mode)
        assertEquals(10, steps(l10, failures(10)).failures)
    }

    @Test fun deferredAllowsOnlyProbesAndTheProbeIntervalGrowsAfterAnHour() {
        val deferred = steps(l5, failures(5))
        assertEquals(300_000L, deferred.nextProbeAtMs)
        val early = ShadowRetryPolicy.step(l5, deferred, RetryInput.AttemptStarted(RetryTrigger.BACKOFF), 299_999, 0.0)
        assertEquals(ShadowVerdict.DEFER, early.verdict)
        val probe = ShadowRetryPolicy.step(l5, deferred, RetryInput.AttemptStarted(RetryTrigger.BACKOFF), 300_000, 0.0)
        assertEquals(ShadowVerdict.ALLOW, probe.verdict)
        assertEquals(600_000L, probe.state.nextProbeAtMs)
        val later = deferred.copy(nextProbeAtMs = 3_700_000)
        val afterHour = ShadowRetryPolicy.step(l5, later, RetryInput.AttemptStarted(RetryTrigger.BACKOFF), 3_700_000, 0.0)
        assertEquals(3_700_000L + 900_000L, afterHour.state.nextProbeAtMs)
    }

    @Test fun jitterComesFromTheCallerAndStaysWithinTwentyPercent() {
        val deferred = steps(l5, failures(5))
        assertEquals(360_000L, ShadowRetryPolicy.probeInterval(l5, deferred, 0, 1.0))
        assertEquals(240_000L, ShadowRetryPolicy.probeInterval(l5, deferred, 0, -1.0))
        assertEquals(360_000L, ShadowRetryPolicy.probeInterval(l5, deferred, 0, 7.0))
    }

    @Test fun refusedUsesAShorterBurst() {
        assertEquals(2, l5.refusedBurst)
        assertEquals(5, l10.refusedBurst)
        assertEquals(ShadowMode.DEFERRED, steps(l5, failures(2, RetryFailureClass.REFUSED)).mode)
        assertEquals(ShadowMode.BURST, steps(l10, failures(4, RetryFailureClass.REFUSED)).mode)
    }

    @Test fun confirmedIdentityMismatchBlocksUntilTheUserAsks() {
        val blocked = steps(l5, failures(1, RetryFailureClass.IDENTITY_MISMATCH))
        assertEquals(ShadowMode.BLOCKED, blocked.mode)
        assertEquals(ShadowVerdict.DEFER, ShadowRetryPolicy.step(l5, blocked, RetryInput.AttemptStarted(RetryTrigger.BACKOFF), 10, 0.0).verdict)
        assertEquals(ShadowMode.BLOCKED, ShadowRetryPolicy.step(l5, blocked, RetryInput.Event(RetryTrigger.NETWORK), 10, 0.0).state.mode)
        val user = ShadowRetryPolicy.step(l5, blocked, RetryInput.AttemptStarted(RetryTrigger.USER), 10, 0.0)
        assertEquals(ShadowVerdict.ALLOW, user.verdict)
        assertEquals(ShadowTransition.RESUMED, user.transition)
        assertEquals(ShadowMode.BURST, user.state.mode)
    }

    @Test fun unclearAuthenticationNeverBlocks() {
        assertEquals(RetryFailureClass.AUTH_UNCLEAR, retryFailureClass(LinkReason.AUTH_ERROR, identityMismatch = false))
        assertEquals(RetryFailureClass.IDENTITY_MISMATCH, retryFailureClass(LinkReason.AUTH_ERROR, identityMismatch = true))
        assertEquals(RetryFailureClass.AUTH_UNCLEAR, retryFailureClass(LinkReason.HANDSHAKE_TIMEOUT, identityMismatch = false))
        assertEquals(ShadowMode.DEFERRED, steps(l5, failures(5, RetryFailureClass.AUTH_UNCLEAR)).mode)
    }

    @Test fun timeoutIsUnreachableNotProofThePeerIsOff() {
        assertEquals(RetryFailureClass.UNREACHABLE, retryFailureClass(LinkReason.CONNECT_TIMEOUT, false))
        assertEquals(RetryFailureClass.UNREACHABLE, retryFailureClass(LinkReason.HOST_UNREACHABLE, false))
        assertEquals(RetryFailureClass.UNKNOWN, retryFailureClass(LinkReason.UNKNOWN, false))
        assertEquals(RetryFailureClass.UNKNOWN, retryFailureClass(LinkReason.PEER_CLOSED, false))
    }

    @Test fun protocolErrorsDeferAfterThreeWithALongProbe() {
        val deferred = steps(l10, failures(3, RetryFailureClass.PROTOCOL))
        assertEquals(ShadowMode.DEFERRED, deferred.mode)
        assertEquals(30 * 60_000L, deferred.nextProbeAtMs)
    }

    @Test fun localFailuresDoNotCountAgainstThePeer() {
        val state = steps(l5, failures(20, RetryFailureClass.LOCAL))
        assertEquals(ShadowMode.IDLE, state.mode)
        assertEquals(0, state.failures)
    }

    @Test fun userRequestDuringCooldownIsAllowedButRateLimited() {
        val deferred = steps(l5, failures(5))
        val first = ShadowRetryPolicy.step(l5, deferred, RetryInput.AttemptStarted(RetryTrigger.USER), 1_000, 0.0)
        assertEquals(ShadowVerdict.ALLOW, first.verdict)
        assertEquals(ShadowMode.BURST, first.state.mode)
        val again = ShadowRetryPolicy.step(l5, first.state, RetryInput.AttemptStarted(RetryTrigger.USER), 3_000, 0.0)
        assertEquals(ShadowVerdict.DEFER, again.verdict)
        assertEquals(ShadowVerdict.ALLOW, ShadowRetryPolicy.step(l5, first.state, RetryInput.AttemptStarted(RetryTrigger.USER), 6_000, 0.0).verdict)
    }

    @Test fun significantEventResumesAMiniBurstAndBurstsOfEventsAreCoalesced() {
        val deferred = steps(l10, failures(10))
        val resumed = ShadowRetryPolicy.step(l10, deferred, RetryInput.Event(RetryTrigger.NETWORK), 1_000, 0.0)
        assertEquals(ShadowTransition.RESUMED, resumed.transition)
        assertEquals(ShadowMode.BURST, resumed.state.mode)
        assertEquals(ShadowTransition.COALESCED, ShadowRetryPolicy.step(l10, resumed.state.copy(mode = ShadowMode.DEFERRED), RetryInput.Event(RetryTrigger.PRESENCE), 20_000, 0.0).transition)
        assertEquals(ShadowMode.DEFERRED, steps(l10, failures(3), start = resumed.state, atMs = 2_000).mode)
        assertEquals(ShadowMode.BURST, steps(l10, failures(2), start = resumed.state, atMs = 2_000).mode)
    }

    @Test fun onlyAnActiveSessionResetsAuthenticationAloneDoesNot() {
        val failing = steps(l5, failures(3))
        // Authentication without a following message is not reported as Active: nothing resets.
        assertEquals(3, failing.failures)
        val active = ShadowRetryPolicy.step(l5, failing, RetryInput.Active, 0, 0.0)
        assertEquals(ShadowTransition.RESET, active.transition)
        assertEquals(ShadowPeerState(), active.state)
        assertNull(ShadowRetryPolicy.step(l5, ShadowPeerState(), RetryInput.Active, 0, 0.0).transition)
    }

    // Shadow evaluator

    @Test fun restartInDeferredRestoresTheStateAndGrantsOneAttemptOnly() {
        val store = MemoryShadowStore()
        val first = shadow(store)
        first.sessionLost(mac)
        repeat(10) { first.attemptStarted(mac, RetryTrigger.BACKOFF); first.attemptFailed(mac, LinkReason.CONNECT_TIMEOUT, false) }
        assertTrue(store.values.keys.containsAll(listOf("l5.$mac", "l10.$mac")))

        clock += 1_000
        val restarted = shadow(store)
        restarted.attemptStarted(mac, RetryTrigger.APP_START)
        restarted.attemptStarted(mac, RetryTrigger.BACKOFF)
        val l5 = predicted(restarted, "l5")
        assertEquals("deferred", l5.getString("mode"))
        assertEquals(1, l5.getInt("wouldAllow"))
        assertEquals(1, l5.getInt("wouldDefer"))
    }

    @Test fun repeatedIdenticalFailuresRecordOnlyStateChanges() {
        val s = shadow()
        s.sessionLost(mac)
        repeat(200) { s.attemptStarted(mac, RetryTrigger.BACKOFF); s.attemptFailed(mac, LinkReason.CONNECT_TIMEOUT, false) }
        assertEquals(listOf("l5_deferred", "l10_deferred"), recorded.map { it.event })
        val actual = peer(s).getJSONObject("actual")
        assertEquals(200, actual.getInt("attempts"))
        assertEquals(200, actual.getJSONObject("failuresByClass").getInt("unreachable"))
    }

    @Test fun storageFailuresNeverEscapeAndAreCounted() {
        val store = MemoryShadowStore(failing = true)
        val s = shadow(store)
        s.sessionLost(mac)
        repeat(6) { s.attemptStarted(mac, RetryTrigger.BACKOFF); s.attemptFailed(mac, LinkReason.CONNECT_TIMEOUT, false) }
        val totals = s.report().getJSONObject("totals")
        assertTrue(totals.getInt("shadowStoreFailures") >= 2)
        assertTrue(totals.getLong("persistentWriteFailures") >= 2)
        assertEquals("deferred", predicted(s, "l5").getString("mode"))
    }

    @Test fun reportSeparatesActualFromPredictedAndExplainsTheEstimate() {
        val s = shadow()
        s.sessionLost(mac)
        repeat(12) { s.attemptStarted(mac, RetryTrigger.BACKOFF); s.attemptFailed(mac, LinkReason.HOST_UNREACHABLE, false) }
        clock += 60_000
        s.attemptStarted(mac, RetryTrigger.PRESENCE)
        s.active(mac)
        val report = s.report()
        assertEquals("shadow", report.getString("mode"))
        assertTrue(report.getString("note").contains("nothing predicted was executed"))
        val p = peer(s)
        assertEquals(13, p.getJSONObject("actual").getInt("attempts"))
        assertEquals(1, p.getJSONObject("actual").getInt("activeRecoveries"))
        assertEquals(60_000L, p.getJSONObject("actual").getLong("lastTimeToActiveMs"))
        val l5 = p.getJSONObject("predicted").getJSONObject("l5")
        assertEquals(13, l5.getInt("wouldAllow") + l5.getInt("wouldDefer"))
        assertTrue(l5.getJSONObject("estimateIfEnforced").getString("note").startsWith("estimate"))
        assertEquals("idle", l5.getString("mode"))
        assertFalse("the full device id must not be exported", report.toString().contains(mac))
    }

    @Test fun writeCounterCountsWritesAndRethrowsFailures() {
        val counter = DiagnosticWriteCounter()
        counter.count { }
        val thrown = runCatching { counter.count { error("io") } }
        assertTrue(thrown.isFailure)
        assertEquals(2L, counter.writes)
        assertEquals(1L, counter.failures)
    }

    @Test fun shadowModeHasNoFeedbackIntoTheRealRetrySchedule() {
        // The real schedule is today's reconnectDelayMillis; shadow observations cannot alter it
        // (RetryShadow has no reference to any scheduler and its methods return Unit).
        fun realSchedule(feed: (Int) -> Unit): List<Long> = (0 until 40).map { attempt -> feed(attempt); reconnectDelayMillis(attempt) }
        val without = realSchedule { }
        val s = shadow()
        val with = realSchedule { s.attemptStarted(mac, RetryTrigger.BACKOFF); s.attemptFailed(mac, LinkReason.CONNECT_TIMEOUT, false) }
        assertEquals(without, with)
    }

    /**
     * SIMULATED (not measured): one hour with an unreachable peer, replaying today's Android backoff
     * (reconnectDelayMillis + 0.5 s mean jitter + 5 s connect timeout per attempt).
     */
    @Test fun simulatedHourOfUnreachablePeer() {
        val s = shadow()
        clock = 0
        s.sessionLost(mac)
        var attempt = 0
        while (clock < 3_600_000L) {
            s.attemptStarted(mac, RetryTrigger.BACKOFF)
            clock += CONNECT_TIMEOUT_MILLIS
            s.attemptFailed(mac, LinkReason.CONNECT_TIMEOUT, false)
            clock += reconnectDelayMillis(attempt++) + 500
        }
        val p = peer(s)
        val actual = p.getJSONObject("actual").getInt("attempts")
        val l5 = p.getJSONObject("predicted").getJSONObject("l5").getInt("wouldAllow")
        val l10 = p.getJSONObject("predicted").getJSONObject("l10").getInt("wouldAllow")
        println("SIMULATED 1h unreachable: actual=$actual l5=$l5 l10=$l10")
        assertTrue(actual > 90)
        assertTrue(l5 in 15..20)
        assertTrue(l10 in 20..25)
    }

    private fun peer(s: RetryShadow): JSONObject = s.report().getJSONArray("peers").getJSONObject(0)
    private fun predicted(s: RetryShadow, name: String): JSONObject = peer(s).getJSONObject("predicted").getJSONObject(name)
}
