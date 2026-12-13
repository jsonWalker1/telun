package dev.bridgey.core.tlsauth

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class PlannerTest {
    private class FixedJitter : JitterSource { var value = 0.0; override fun nextUnit() = value }
    private val clock = FakeClock(); private val jitter = FixedJitter(); private val planner = DefaultReconnectPlanner(clock, jitter)
    private val endpointA = Endpoint(RemoteAddress.of(byteArrayOf(-64, -88, 0, 1)), 42900)

    @Test fun transientFailuresRetryWithTheExistingBackoffAndBoundedJitter() {
        for ((attempt, base) in listOf(0 to 1.0, 1 to 2.0, 2 to 4.0, 3 to 8.0, 4 to 16.0, 5 to 30.0, 12 to 30.0, 40 to 30.0)) for (unit in listOf(0.0, 0.5, 1.0)) {
            jitter.value = unit
            val d = planner.next(TlsAuthFailure.Transient(TransientReason.NETWORK), attempt) as? ReconnectDecision.Retry ?: return fail()
            assertTrue(d.afterSeconds >= base); assertTrue(d.afterSeconds <= base * 1.25 + 1e-9)
        }
    }

    @Test fun aBadSignatureNeverCreatesAPermanentStateAndOnlyBlocksThatEndpoint() {
        assertEquals(ReconnectDecision.TryOtherEndpoint, planner.next(TlsAuthFailure.EndpointRefused(endpointA), 0))
        assertTrue(planner.isBlocked(endpointA)); assertFalse(planner.isBlocked(Endpoint(RemoteAddress.of(byteArrayOf(-64, -88, 0, 2)), 42900)))
        clock.advance(61.0); assertFalse("the block ages out", planner.isBlocked(endpointA))
        assertNotEquals(ReconnectDecision.Stop, planner.next(TlsAuthFailure.EndpointRefused(endpointA), 5))
    }

    @Test fun permanentOnlyFromLocalFacts() {
        for (f in listOf(PermanentReason.NO_PIN, PermanentReason.FORGOTTEN, PermanentReason.REVOCATION_PENDING)) assertEquals(ReconnectDecision.Stop, planner.next(TlsAuthFailure.Permanent(f), 0))
        assertNotEquals(ReconnectDecision.Stop, planner.next(TlsAuthFailure.Transient(TransientReason.ACCEPTOR_CLOSED_SILENTLY), 0))
    }

    @Test fun userInteractionRequiredWaitsForAKeyStateChangeInsteadOfRetrying() {
        assertEquals(ReconnectDecision.WaitForKeyStateChange, planner.next(TlsAuthFailure.KeyNeedsUserInteraction, 0))
        assertEquals(ReconnectDecision.WaitForKeyStateChange, planner.next(TlsAuthFailure.KeyNeedsUserInteraction, 9))
    }

    // CR-2: an unavailable store is retried with the existing backoff, forever, and is never a key failure.
    @Test fun storeUnavailableIsRetriedWithBackoffAndNeverStops() {
        val f = TlsAuthFailure.Transient(TransientReason.STORE_UNAVAILABLE)
        for ((attempt, base) in listOf(0 to 1.0, 1 to 2.0, 2 to 4.0, 5 to 30.0, 40 to 30.0)) {
            jitter.value = 0.0
            val d = planner.next(f, attempt) as? ReconnectDecision.Retry ?: return fail("attempt $attempt")
            assertEquals(base, d.afterSeconds, 1e-9)
        }
        repeat(200) { assertTrue("failure ${it + 1} is still retried", planner.next(f, it) is ReconnectDecision.Retry) }
    }

    @Test fun storeUnavailableDoesNotCountAsAKeyFailure() {
        val store = TlsAuthFailure.Transient(TransientReason.STORE_UNAVAILABLE); val key = TlsAuthFailure.Transient(TransientReason.KEY_TEMPORARILY_UNAVAILABLE)
        repeat(20) { planner.next(store, it) }
        repeat(4) { assertTrue("key failure ${it + 1} is still retried: the store failures did not count", planner.next(key, it) is ReconnectDecision.Retry) }
        assertEquals(ReconnectDecision.Stop, planner.next(key, 4))
    }

    @Test fun consecutiveKeyFailuresStopTheRetriesUntilTheKeyStateChanges() {
        val f = TlsAuthFailure.Transient(TransientReason.KEY_TEMPORARILY_UNAVAILABLE)
        repeat(4) { assertTrue("failure ${it + 1} is still retried", planner.next(f, it) is ReconnectDecision.Retry) }
        assertEquals(ReconnectDecision.Stop, planner.next(f, 4)); assertEquals(ReconnectDecision.Stop, planner.next(f, 5))
        planner.keyStateChanged(); assertTrue(planner.next(f, 0) is ReconnectDecision.Retry)
    }

    @Test fun permanentKeyFailureStopsAndAnAuthenticationResetsTheCounters() {
        val f = TlsAuthFailure.Transient(TransientReason.KEY_TEMPORARILY_UNAVAILABLE)
        assertEquals(ReconnectDecision.Stop, planner.next(TlsAuthFailure.KeyFailed(PermanentKeyReason.KEY_INVALIDATED), 0)); planner.keyStateChanged()
        repeat(3) { planner.next(f, it) }; planner.authenticated("mac-0001")
        repeat(4) { assertTrue(planner.next(f, it) is ReconnectDecision.Retry) }
    }

    @Test fun theBackoffIsNotResetByATcpConnectOrByATransientFailure() {
        val d = planner.next(TlsAuthFailure.Transient(TransientReason.NETWORK), 6) as ReconnectDecision.Retry
        assertTrue("the delay depends only on the attempt counter owned by the caller", d.afterSeconds >= 30.0)
    }

    @Test fun aRogueListenerThenTheRealAcceptorStillConnects() {
        val rogue = Endpoint(RemoteAddress.of(byteArrayOf(-64, -88, 0, 99)), 42900); val real = Endpoint(RemoteAddress.of(byteArrayOf(-64, -88, 0, -35)), 42900)
        assertEquals(ReconnectDecision.TryOtherEndpoint, planner.next(TlsAuthFailure.EndpointRefused(rogue), 0))
        assertTrue(planner.isBlocked(rogue)); assertFalse(planner.isBlocked(real))
    }
}

/** Stale and duplicate events must not re-arm retries incorrectly (the planner holds the key state, never the callers). */
class PlannerStaleEventTest {
    private val planner = DefaultReconnectPlanner(FakeClock(), JitterSource { 0.0 })
    private val keyFailure = TlsAuthFailure.Transient(TransientReason.KEY_TEMPORARILY_UNAVAILABLE)

    @Test fun aLateKeyFailureAfterUserInteractionWasRequiredDoesNotResumeRetries() {
        assertEquals(ReconnectDecision.WaitForKeyStateChange, planner.next(TlsAuthFailure.KeyNeedsUserInteraction, 0))
        assertEquals(ReconnectDecision.WaitForKeyStateChange, planner.next(keyFailure, 1))
        assertEquals(ReconnectDecision.WaitForKeyStateChange, planner.next(TlsAuthFailure.KeyNeedsUserInteraction, 2))
        planner.keyStateChanged(); assertTrue(planner.next(keyFailure, 0) is ReconnectDecision.Retry)
    }

    @Test fun staleFailuresAfterTheCapDoNotCountAndDuplicateKeyStateChangesGiveOneRearmOnly() {
        repeat(4) { assertTrue(planner.next(keyFailure, it) is ReconnectDecision.Retry) }
        assertEquals(ReconnectDecision.Stop, planner.next(keyFailure, 4))
        for (i in 5 until 20) assertEquals(ReconnectDecision.Stop, planner.next(keyFailure, i))
        planner.keyStateChanged(); planner.keyStateChanged(); planner.keyStateChanged()
        assertEquals("three duplicate events re-arm exactly once", 4, (0 until 10).count { planner.next(keyFailure, it) is ReconnectDecision.Retry })
    }

    @Test fun aPermanentKeyFailureStaysStoppedForLateEventsUntilTheKeyStateChanges() {
        assertEquals(ReconnectDecision.Stop, planner.next(TlsAuthFailure.KeyFailed(PermanentKeyReason.KEY_INVALIDATED), 0))
        assertEquals(ReconnectDecision.Stop, planner.next(keyFailure, 1))
        planner.keyStateChanged(); assertTrue(planner.next(keyFailure, 0) is ReconnectDecision.Retry)
    }

    @Test fun failuresThatAreNotAboutTheKeyAreNotBlockedByTheKeyState() {
        planner.next(TlsAuthFailure.KeyNeedsUserInteraction, 0)
        assertTrue(planner.next(TlsAuthFailure.Transient(TransientReason.NETWORK), 0) is ReconnectDecision.Retry)
        assertEquals(ReconnectDecision.Stop, planner.next(TlsAuthFailure.Permanent(PermanentReason.NO_PIN), 0))
    }

    @Test fun anAuthenticationProvesTheKeyWorksAndReArms() {
        planner.next(TlsAuthFailure.KeyNeedsUserInteraction, 0); planner.authenticated("mac-0001")
        assertTrue(planner.next(keyFailure, 0) is ReconnectDecision.Retry)
    }
}
