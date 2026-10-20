package dev.bridgey.android

import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.assertEquals
import org.junit.Test

/** POC-1 decision logic (pure): CLASSIFY + DECIDE for one peer link. */
class LinkRecoveryPocTest {
    private val policy = LinkRecoveryPolicy(backoffMs = { 1_000L * (it + 1) })

    private fun authenticated(age: Long, probe: Long? = null, traffic: Boolean = true, recovering: Boolean = false) =
        LinkObservation(LinkPhase.AUTHENTICATED, lastReceivedAgeMs = age, probeOutstandingMs = probe, trafficSinceConnected = traffic, recovering = recovering)

    // 1. A working session is never restarted.
    @Test fun aWorkingSessionIsLeftAlone() {
        val decision = policy.decide(authenticated(age = 9_000))
        assertEquals(LinkHealth.HEALTHY, decision.health)
        assertEquals(RecoveryAction.NONE, decision.action)
    }

    // 2. A stale session is probed first, and closed only when the probe goes unanswered.
    @Test fun aQuietSessionIsProbedBeforeItIsDeclaredDead() {
        assertEquals(RecoveryAction.PROBE, policy.decide(authenticated(age = 16_000)).action)
        assertEquals(LinkHealth.SUSPECT, policy.decide(authenticated(age = 17_000, probe = 1_000)).health)
        assertEquals(RecoveryAction.NONE, policy.decide(authenticated(age = 17_000, probe = 1_000)).action)
        val dead = policy.decide(authenticated(age = 21_000, probe = 5_000))
        assertEquals(LinkHealth.DEAD, dead.health)
        assertEquals(RecoveryAction.CLOSE_STALE_SESSION, dead.action)
    }

    @Test fun aSessionSilentPastTheHeartbeatTimeoutIsDeadEvenWithoutAProbe() {
        assertEquals(RecoveryAction.CLOSE_STALE_SESSION, policy.decide(authenticated(age = 30_000)).action)
        // Without negotiated heartbeat the existing 90 s ceiling applies (probe pending, not yet timed out).
        val legacy = LinkObservation(LinkPhase.AUTHENTICATED, lastReceivedAgeMs = 40_000, heartbeatSupported = false, probeOutstandingMs = 1_000, trafficSinceConnected = true)
        assertEquals(LinkHealth.SUSPECT, policy.decide(legacy).health)
    }

    // 3. No network: nothing to dial, no attempts burned.
    @Test fun withoutANetworkRecoveryWaits() {
        val decision = policy.decide(LinkObservation(LinkPhase.NONE, networkAvailable = false))
        assertEquals(LinkHealth.BLOCKED, decision.health)
        assertEquals(RecoveryAction.WAIT_FOR_NETWORK, decision.action)
    }

    @Test fun withoutAnEndpointRecoveryWaitsForDiscovery() {
        assertEquals(RecoveryAction.WAIT_FOR_DISCOVERY, policy.decide(LinkObservation(LinkPhase.NONE, endpointKnown = false)).action)
    }

    // 4. Discovered but not reachable over TCP: dials, backs off, then stops.
    @Test fun aDiscoveredButUnreachablePeerIsRetriedWithBackoffAndABudget() {
        assertEquals(RecoveryAction.DIAL, policy.decide(LinkObservation(LinkPhase.NONE)).action)
        assertEquals(RecoveryAction.WAIT_BACKOFF, policy.decide(LinkObservation(LinkPhase.NONE, failedAttempts = 2, msSinceLastAttempt = 500)).action)
        assertEquals(RecoveryAction.DIAL, policy.decide(LinkObservation(LinkPhase.NONE, failedAttempts = 2, msSinceLastAttempt = 2_500)).action)
        // 6. A failed recovery does not repeat forever.
        val exhausted = policy.decide(LinkObservation(LinkPhase.NONE, failedAttempts = 8, msSinceLastAttempt = 60_000))
        assertEquals(LinkHealth.BLOCKED, exhausted.health)
        assertEquals(RecoveryAction.GIVE_UP, exhausted.action)
    }

    // 5 + 8. Recovery counts only once the new authenticated session carried traffic.
    @Test fun anAuthenticatedSessionWithoutTrafficIsNotAVerifiedRecovery() {
        assertEquals(LinkHealth.RECOVERING, policy.decide(LinkObservation(LinkPhase.CONNECTING)).health)
        assertEquals(LinkHealth.RECOVERING, policy.decide(authenticated(age = 1_000, traffic = false, recovering = true)).health)
        assertEquals(LinkHealth.RECOVERED_VERIFIED, policy.decide(authenticated(age = 1_000, traffic = true, recovering = true)).health)
        // A new session that never carries traffic is dead at the heartbeat timeout, not "recovered".
        assertEquals(RecoveryAction.CLOSE_STALE_SESSION, policy.decide(authenticated(age = 30_000, traffic = false, recovering = true)).action)
    }

    // 7. Concurrent recovery requests: one in-flight dial, never a second one.
    @Test fun aDialInFlightIsNotDuplicated() {
        assertEquals(RecoveryAction.NONE, policy.decide(LinkObservation(LinkPhase.NONE, dialInFlight = true)).action)
    }

    @Test fun concurrentRecoveryRequestsGetExactlyOneToken() {
        val gate = RecoveryGate()
        val winners = AtomicInteger()
        val start = CountDownLatch(1)
        val pool = Executors.newFixedThreadPool(8)
        repeat(8) { pool.execute { start.await(); if (gate.tryBegin("mac")) winners.incrementAndGet() } }
        start.countDown()
        pool.shutdown()
        pool.awaitTermination(5, TimeUnit.SECONDS)
        assertEquals(1, winners.get())
        gate.finish("mac")
        assertEquals(true, gate.tryBegin("mac"))
        assertEquals(true, gate.tryBegin("other-mac")) // per peer
    }
}
