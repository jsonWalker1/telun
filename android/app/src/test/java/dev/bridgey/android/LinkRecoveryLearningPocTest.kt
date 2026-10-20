package dev.bridgey.android

import kotlin.random.Random
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LinkRecoveryLearningPocTest {
    private val day = 24L * 60 * 60 * 1000
    private val now = 100 * day
    private val all = RecoveryStrategy.entries.toSet()
    private val network = RecoveryContext(OutageKind.NETWORK)
    private val policy = AdaptiveRecoveryPolicy()

    private fun episodes(strategy: RecoveryStrategy, outcome: StrategyOutcome, count: Int, at: Long = now, context: RecoveryContext = network) =
        List(count) { RecoveryExperience(context.key, strategy, outcome, null, at - it) }

    private val refresh = RecoveryStrategy.REFRESH_DISCOVERY_THEN_DIAL
    private val default = RecoveryStrategy.BACKOFF_THEN_DIAL

    // 1 + 10. No or too little history -> the safe default.
    @Test fun withoutHistoryTheSafeDefaultIsUsed() {
        val r = policy.recommend(network, all, emptyList(), now)
        assertEquals(default, r.strategy)
        assertFalse(r.adapted)
    }

    // 2. One success does not flip the decision.
    @Test fun oneSuccessIsNotEnough() {
        val r = policy.recommend(network, all, episodes(refresh, StrategyOutcome.SUCCEEDED, 1), now)
        assertEquals(default, r.strategy)
        assertFalse(r.adapted)
    }

    // 3. A strategy that keeps succeeding (where the default keeps failing) is preferred.
    @Test fun aRepeatedlySuccessfulStrategyGainsPreference() {
        val history = episodes(refresh, StrategyOutcome.SUCCEEDED, 8) + episodes(default, StrategyOutcome.FAILED, 6)
        val r = policy.recommend(network, all, history, now)
        assertEquals(refresh, r.strategy)
        assertTrue(r.adapted)
        assertTrue(r.confidence > 0.5)
    }

    // 4. A strategy that keeps failing loses that preference.
    @Test fun aRepeatedlyFailingStrategyLosesPreference() {
        val good = episodes(refresh, StrategyOutcome.SUCCEEDED, 8, at = now - 2 * day) + episodes(default, StrategyOutcome.FAILED, 6, at = now - 2 * day)
        val nowFailing = episodes(refresh, StrategyOutcome.FAILED, 12) + episodes(default, StrategyOutcome.SUCCEEDED, 6)
        assertEquals(default, policy.recommend(network, all, good + nowFailing, now).strategy)
    }

    // 5. UNKNOWN counts neither way.
    @Test fun unknownOutcomesAreNeitherSuccessNorFailure() {
        val e = policy.estimate(episodes(refresh, StrategyOutcome.UNKNOWN, 50), network, refresh, now)
        assertEquals(0.0, e.n, 0.0)
    }

    // 6. A recovery the strategy did not cause is not credited to it.
    @Test fun aCoincidentalRecoveryIsNotCredited() {
        assertEquals(StrategyOutcome.COINCIDENTAL, attributeOutcome(verified = true, byOwnDial = false, msSinceStrategyStarted = 1_000, budgetExhausted = false))
        assertEquals(StrategyOutcome.SUCCEEDED, attributeOutcome(verified = true, byOwnDial = true, msSinceStrategyStarted = 1_000, budgetExhausted = false))
        assertEquals(StrategyOutcome.FAILED, attributeOutcome(verified = true, byOwnDial = true, msSinceStrategyStarted = 90_000, budgetExhausted = false))
        assertEquals(StrategyOutcome.UNKNOWN, attributeOutcome(verified = false, byOwnDial = false, msSinceStrategyStarted = null, budgetExhausted = false))
        val history = episodes(refresh, StrategyOutcome.COINCIDENTAL, 30) + episodes(default, StrategyOutcome.FAILED, 6)
        assertEquals(0.0, policy.estimate(history, network, refresh, now).n, 0.0)
        assertEquals(default, policy.recommend(network, all, history, now).strategy)
    }

    // 7. Old experience fades.
    @Test fun staleExperienceHasLimitedInfluence() {
        val old = episodes(refresh, StrategyOutcome.SUCCEEDED, 10, at = now - 90 * day) + episodes(default, StrategyOutcome.FAILED, 10, at = now - 90 * day)
        val e = policy.estimate(old, network, refresh, now)
        assertTrue("90 days at a 14-day half-life weigh ~1%", e.n < 0.2)
        assertEquals(default, policy.recommend(network, all, old, now).strategy)
    }

    // 8. Only allowed strategies are ever returned.
    @Test fun recommendationsStayInsideTheAllowedSet() {
        val history = episodes(refresh, StrategyOutcome.SUCCEEDED, 20) + episodes(default, StrategyOutcome.FAILED, 20)
        val allowed = setOf(default, RecoveryStrategy.DIAL_KNOWN_ENDPOINT)
        assertTrue(policy.recommend(network, allowed, history, now).strategy in allowed)
        assertEquals(RecoveryStrategy.DIAL_KNOWN_ENDPOINT, policy.recommend(network, setOf(RecoveryStrategy.DIAL_KNOWN_ENDPOINT), history, now).strategy)
    }

    // 9. Deterministic.
    @Test fun sameInputSameOutput() {
        val history = episodes(refresh, StrategyOutcome.SUCCEEDED, 8) + episodes(default, StrategyOutcome.FAILED, 6) +
            episodes(RecoveryStrategy.DIAL_KNOWN_ENDPOINT, StrategyOutcome.SUCCEEDED, 8)
        val first = policy.recommend(network, all, history, now)
        repeat(20) { assertEquals(first, policy.recommend(network, all, history.shuffled(Random(it)), now)) }
    }

    // 11. A restart (serialise + reload) keeps the same experience and decision.
    @Test fun experienceSurvivesARestartConsistently() {
        val log = RecoveryExperienceLog(limit = 50)
        (episodes(refresh, StrategyOutcome.SUCCEEDED, 8) + episodes(default, StrategyOutcome.FAILED, 6)).forEach(log::add)
        val reloaded = RecoveryExperienceLog.fromJson(log.toJson(), limit = 50)
        assertEquals(log.snapshot(), reloaded.snapshot())
        assertEquals(policy.recommend(network, all, log.snapshot(), now), policy.recommend(network, all, reloaded.snapshot(), now))
        assertFalse("no device ids or addresses", log.toJson().contains("192.168") || log.toJson().contains("deviceId"))
        assertEquals(0, RecoveryExperienceLog.fromJson("garbage").snapshot().size)
    }

    @Test fun theLogIsBounded() {
        val log = RecoveryExperienceLog(limit = 5)
        episodes(refresh, StrategyOutcome.SUCCEEDED, 20).forEach(log::add)
        assertEquals(5, log.snapshot().size)
    }

    // 12. Security failures are never adapted, whatever the history says.
    @Test fun securityFailuresCannotBeLearnedAround() {
        val security = RecoveryContext(OutageKind.of(LinkReason.AUTH_ERROR))
        assertEquals(OutageKind.SECURITY, security.kind)
        assertEquals(OutageKind.SECURITY, OutageKind.of(LinkReason.PROTOCOL_ERROR))
        val poisoned = episodes(RecoveryStrategy.DIAL_KNOWN_ENDPOINT, StrategyOutcome.SUCCEEDED, 100, context = security)
        val r = policy.recommend(security, all, poisoned, now)
        assertEquals(default, r.strategy)
        assertFalse(r.adapted)
    }

    @Test fun withoutANetworkNothingIsAdapted() {
        val offline = RecoveryContext(OutageKind.NETWORK, networkAvailable = false)
        val history = episodes(refresh, StrategyOutcome.SUCCEEDED, 20, context = offline)
        assertEquals(default, policy.recommend(offline, all, history, now).strategy)
    }

    // Comparison: fixed default vs adaptive, deterministic simulation (NOT hardware measurements).

    @Test fun simulationRoamingNetworkAdaptiveBeatsTheFixedDefault() {
        val result = RecoverySimulation.compare(RecoverySimulation.Environment.ROAMING, episodes = 300, seed = 7)
        println("SIMULATION roaming: $result")
        assertTrue(result.adaptive.successRate >= result.fixed.successRate)
        assertTrue(result.adaptive.meanRecoveryMs < result.fixed.meanRecoveryMs)
        assertTrue(result.adaptive.wastedAttempts < result.fixed.wastedAttempts)
    }

    @Test fun simulationPeerRestartsAdaptationDoesNotDegrade() {
        val result = RecoverySimulation.compare(RecoverySimulation.Environment.PEER_RESTARTS, episodes = 300, seed = 7)
        println("SIMULATION peer restarts: $result")
        assertTrue(result.adaptive.successRate >= result.fixed.successRate - 0.03)
        assertTrue("worse choices stay rare", result.adaptiveWorseEpisodes <= 300 * 0.1)
    }

    @Test fun simulationIsDeterministic() {
        assertEquals(
            RecoverySimulation.compare(RecoverySimulation.Environment.ROAMING, episodes = 100, seed = 3),
            RecoverySimulation.compare(RecoverySimulation.Environment.ROAMING, episodes = 100, seed = 3),
        )
    }
}

/**
 * Deterministic outage simulation (seeded). Per episode one network situation is drawn and every
 * strategy is evaluated on that SAME situation, so the comparison is paired. Model:
 * - after a roam the known endpoint is stale until discovery sees the new one: ~3 s after an
 *   explicit discovery restart, ~45 s on its own;
 * - the peer itself may need time to come back;
 * - sometimes the peer dials in first (a recovery no local strategy caused);
 * - attempts: BACKOFF/REFRESH use the real reconnectDelayMillis schedule, DIAL_KNOWN every 2 s;
 *   all bounded by 8 attempts; success counts only within the 30 s target.
 */
internal object RecoverySimulation {
    enum class Environment(val staleProbability: Double, val peerBackMs: List<Long>, val inboundProbability: Double) {
        /** Phone roams / Wi-Fi reassociates: endpoints often go stale, the peer is fine. */
        ROAMING(staleProbability = 0.7, peerBackMs = listOf(0, 0, 1_000), inboundProbability = 0.1),
        /** The Mac app restarts or sleeps: endpoints stay valid, the peer needs time. */
        PEER_RESTARTS(staleProbability = 0.05, peerBackMs = listOf(2_000, 8_000, 20_000), inboundProbability = 0.2),
    }

    data class Metrics(val successRate: Double, val meanRecoveryMs: Long, val wastedAttempts: Int)
    data class Comparison(val fixed: Metrics, val adaptive: Metrics, val adaptiveWorseEpisodes: Int, val adaptedEpisodes: Int)

    private data class Situation(val stale: Boolean, val peerBackMs: Long, val inboundAtMs: Long?)
    private data class Run(val recoveredAtMs: Long?, val byOwnDial: Boolean, val attemptsUsed: Int, val budgetExhausted: Boolean)

    private const val TARGET_MS = 30_000L
    private const val MAX_ATTEMPTS = 8

    private fun attemptTimes(strategy: RecoveryStrategy): List<Long> = when (strategy) {
        RecoveryStrategy.DIAL_KNOWN_ENDPOINT -> List(MAX_ATTEMPTS) { it * 2_000L }
        RecoveryStrategy.BACKOFF_THEN_DIAL -> backoffSchedule(0)
        RecoveryStrategy.REFRESH_DISCOVERY_THEN_DIAL -> backoffSchedule(3_000)
    }

    private fun backoffSchedule(offset: Long): List<Long> {
        var t = offset
        return List(MAX_ATTEMPTS) { t += reconnectDelayMillis(it); t }
    }

    private fun run(strategy: RecoveryStrategy, s: Situation): Run {
        val endpointOkAt = when {
            !s.stale -> 0L
            strategy == RecoveryStrategy.REFRESH_DISCOVERY_THEN_DIAL -> 3_000L
            else -> 45_000L
        }
        val readyAt = maxOf(endpointOkAt, s.peerBackMs)
        val times = attemptTimes(strategy)
        val index = times.indexOfFirst { it >= readyAt }
        val ownAt = if (index >= 0) times[index] else null
        return when {
            s.inboundAtMs != null && (ownAt == null || s.inboundAtMs < ownAt) ->
                Run(s.inboundAtMs, byOwnDial = false, attemptsUsed = times.count { it < s.inboundAtMs }, budgetExhausted = false)
            ownAt != null -> Run(ownAt, byOwnDial = true, attemptsUsed = index + 1, budgetExhausted = false)
            else -> Run(null, byOwnDial = false, attemptsUsed = MAX_ATTEMPTS, budgetExhausted = true)
        }
    }

    private fun Run.wasted(): Int = if (byOwnDial) attemptsUsed - 1 else attemptsUsed
    private fun Run.withinTarget(): Boolean = recoveredAtMs != null && recoveredAtMs <= TARGET_MS

    fun compare(environment: Environment, episodes: Int, seed: Int): Comparison {
        val random = Random(seed)
        val policy = AdaptiveRecoveryPolicy(explorationPerStrategy = 3)
        val context = RecoveryContext(OutageKind.NETWORK)
        val log = RecoveryExperienceLog(limit = 200)
        val fixedRuns = mutableListOf<Run>()
        val adaptiveRuns = mutableListOf<Run>()
        var worse = 0
        var adapted = 0
        repeat(episodes) { i ->
            val situation = Situation(
                stale = random.nextDouble() < environment.staleProbability,
                peerBackMs = environment.peerBackMs[random.nextInt(environment.peerBackMs.size)],
                inboundAtMs = if (random.nextDouble() < environment.inboundProbability) random.nextLong(1_000, 40_000) else null,
            )
            val at = i * 60_000L
            val fixed = run(RecoveryStrategy.BACKOFF_THEN_DIAL, situation)
            val recommendation = policy.recommend(context, RecoveryStrategy.entries.toSet(), log.snapshot(), at)
            if (recommendation.adapted) adapted++
            val adaptive = run(recommendation.strategy, situation)
            fixedRuns += fixed
            adaptiveRuns += adaptive
            if ((fixed.withinTarget() && !adaptive.withinTarget()) ||
                (fixed.withinTarget() && adaptive.withinTarget() && adaptive.recoveredAtMs!! > fixed.recoveredAtMs!!)
            ) worse++
            val outcome = attributeOutcome(
                verified = adaptive.recoveredAtMs != null,
                byOwnDial = adaptive.byOwnDial,
                msSinceStrategyStarted = adaptive.recoveredAtMs,
                budgetExhausted = adaptive.budgetExhausted,
                targetMs = TARGET_MS,
            )
            log.add(RecoveryExperience(context.key, recommendation.strategy, outcome, adaptive.recoveredAtMs, at))
        }
        return Comparison(metrics(fixedRuns), metrics(adaptiveRuns), worse, adapted)
    }

    private fun metrics(runs: List<Run>): Metrics {
        val recovered = runs.filter { it.withinTarget() }
        return Metrics(
            successRate = recovered.size.toDouble() / runs.size,
            meanRecoveryMs = runs.map { it.recoveredAtMs ?: 120_000L }.average().toLong(),
            wastedAttempts = runs.sumOf { it.wasted() },
        )
    }
}
