package dev.bridgey.android

import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.sqrt
import org.json.JSONArray
import org.json.JSONObject

// POC-2: ADAPTIVE CONNECTIVITY LEARNING (proof of concept, NOT wired into the app)
//
// Learns, per kind of outage, which of a FIXED set of safe recovery strategies tends to produce a
// verified session (POC-1's RECOVERED_VERIFIED), and recommends it - or the safe default when the
// evidence is thin. Deterministic: same context + same history -> same recommendation. Local only.
// Nothing in the production Core calls this.

/** The only strategies that may ever be recommended. Each maps to behavior Bridgey can do today. */
internal enum class RecoveryStrategy {
    /** Today's behavior: dial the known endpoint on the existing exponential backoff. The default. */
    BACKOFF_THEN_DIAL,
    /** Dial the known endpoint right away, then on a short fixed interval (bounded by the budget). */
    DIAL_KNOWN_ENDPOINT,
    /** Restart discovery first (Android NsdDiscoveryService.restartNsd), then dial on backoff. */
    REFRESH_DISCOVERY_THEN_DIAL,
}

/** Similar situations share experience. Built only from Diagnostics V1 reasons and local signals. */
internal enum class OutageKind {
    NETWORK, PEER_GONE, STALE_SESSION, TIMEOUT, SECURITY, OTHER;

    companion object {
        fun of(reason: LinkReason): OutageKind = when (reason) {
            LinkReason.NETWORK_LOST, LinkReason.HOST_UNREACHABLE, LinkReason.NETWORK_UNREACHABLE -> NETWORK
            LinkReason.PEER_CLOSED, LinkReason.CONNECTION_REFUSED -> PEER_GONE
            LinkReason.HEARTBEAT, LinkReason.READ_WRITE_ERROR -> STALE_SESSION
            LinkReason.CONNECT_TIMEOUT, LinkReason.HANDSHAKE_TIMEOUT -> TIMEOUT
            // Never adapted: recovery must not learn its way around authentication or the protocol.
            LinkReason.AUTH_ERROR, LinkReason.PROTOCOL_ERROR -> SECURITY
            LinkReason.LOCAL_ERROR, LinkReason.UNKNOWN -> OTHER
        }
    }
}

internal data class RecoveryContext(val kind: OutageKind, val networkAvailable: Boolean = true) {
    val key: String get() = "${kind.name.lowercase()}:${if (networkAvailable) "net" else "nonet"}"
}

internal enum class StrategyOutcome {
    /** A verified session (traffic after authentication) produced by this strategy's own dial, in time. */
    SUCCEEDED,
    /** The strategy used up its attempt budget, or its own verified session came too late. */
    FAILED,
    /** The outcome was not observed (e.g. the app stopped). Counts neither way. */
    UNKNOWN,
    /** The link came back, but not through this strategy (e.g. the peer dialled in). */
    COINCIDENTAL,
}

/** One remembered episode. No device ids, addresses, BSSIDs or content. */
internal data class RecoveryExperience(
    val contextKey: String,
    val strategy: RecoveryStrategy,
    val outcome: StrategyOutcome,
    val timeToVerifiedMs: Long?,
    val atMs: Long,
) {
    fun toJson(): JSONObject = JSONObject()
        .put("context", contextKey).put("strategy", strategy.name).put("outcome", outcome.name).put("at", atMs)
        .apply { timeToVerifiedMs?.let { put("timeToVerifiedMs", it) } }

    companion object {
        fun fromJson(json: JSONObject): RecoveryExperience? = runCatching {
            RecoveryExperience(
                contextKey = json.getString("context"),
                strategy = RecoveryStrategy.valueOf(json.getString("strategy")),
                outcome = StrategyOutcome.valueOf(json.getString("outcome")),
                timeToVerifiedMs = if (json.has("timeToVerifiedMs")) json.getLong("timeToVerifiedMs") else null,
                atMs = json.getLong("at"),
            )
        }.getOrNull()
    }
}

/**
 * Attribution: success is credited to a strategy only when ITS dial produced the verified session
 * within [targetMs] (recovery must be fast to count); its own verified session after that counts as
 * a failure (too slow). A verified session it did not produce (the peer dialled in) is COINCIDENTAL
 * and counts neither way - the last strategy before a recovery is never assumed to be its cause.
 */
internal fun attributeOutcome(
    verified: Boolean,
    byOwnDial: Boolean,
    msSinceStrategyStarted: Long?,
    budgetExhausted: Boolean,
    targetMs: Long = 30_000,
): StrategyOutcome = when {
    verified && byOwnDial && msSinceStrategyStarted != null ->
        if (msSinceStrategyStarted <= targetMs) StrategyOutcome.SUCCEEDED else StrategyOutcome.FAILED
    verified -> StrategyOutcome.COINCIDENTAL
    budgetExhausted -> StrategyOutcome.FAILED
    else -> StrategyOutcome.UNKNOWN
}

internal data class StrategyRecommendation(
    val strategy: RecoveryStrategy,
    val why: String,
    /** Conservative estimate (lower bound) of the success rate behind the choice, 0..1. */
    val confidence: Double,
    /** False = not enough evidence; the safe default was used. */
    val adapted: Boolean,
)

/** Bounded local memory of episodes (newest kept). */
internal class RecoveryExperienceLog(private val limit: Int = 200) {
    private val entries = ArrayDeque<RecoveryExperience>()

    @Synchronized fun add(experience: RecoveryExperience) {
        entries.addLast(experience)
        while (entries.size > limit) entries.removeFirst()
    }

    @Synchronized fun snapshot(): List<RecoveryExperience> = entries.toList()

    @Synchronized fun toJson(): String = JSONArray().apply { entries.forEach { put(it.toJson()) } }.toString()

    companion object {
        fun fromJson(value: String, limit: Int = 200): RecoveryExperienceLog = RecoveryExperienceLog(limit).apply {
            runCatching { JSONArray(value) }.getOrNull()?.let { array ->
                for (i in 0 until array.length()) RecoveryExperience.fromJson(array.getJSONObject(i))?.let(::add)
            }
        }
    }
}

/**
 * Beta-Bernoulli per (context, strategy) with a neutral prior, exponential ageing and a lower
 * confidence bound. A strategy replaces the default only when it has enough (aged) evidence AND its
 * pessimistic success estimate beats the default's optimistic one - so one lucky episode cannot
 * flip the decision, and a strategy that keeps failing loses its preference.
 */
internal data class AdaptiveRecoveryPolicy(
    val default: RecoveryStrategy = RecoveryStrategy.BACKOFF_THEN_DIAL,
    val priorSuccesses: Double = 1.0,
    val priorFailures: Double = 1.0,
    val minEvidence: Double = 4.0,
    val halfLifeMs: Long = 14L * 24 * 60 * 60 * 1000,
    val z: Double = 1.0,
    /**
     * Learning mode only (0 = off, the default): try each allowed strategy this many times per
     * context before adapting. Off, the policy never deviates from the default without evidence.
     */
    val explorationPerStrategy: Int = 0,
) {
    internal data class Estimate(val successes: Double, val failures: Double) {
        val n: Double get() = successes + failures
        fun mean(priorS: Double, priorF: Double) = (successes + priorS) / (n + priorS + priorF)
        fun std(priorS: Double, priorF: Double): Double {
            val total = n + priorS + priorF
            val m = mean(priorS, priorF)
            return sqrt(m * (1 - m) / (total + 1))
        }
    }

    fun estimate(history: List<RecoveryExperience>, context: RecoveryContext, strategy: RecoveryStrategy, nowMs: Long): Estimate {
        var s = 0.0
        var f = 0.0
        history.filter { it.contextKey == context.key && it.strategy == strategy }.forEach {
            val weight = exp(-ln(2.0) * (nowMs - it.atMs).coerceAtLeast(0) / halfLifeMs)
            when (it.outcome) {
                StrategyOutcome.SUCCEEDED -> s += weight
                StrategyOutcome.FAILED -> f += weight
                StrategyOutcome.UNKNOWN, StrategyOutcome.COINCIDENTAL -> Unit
            }
        }
        return Estimate(s, f)
    }

    fun recommend(
        context: RecoveryContext,
        allowed: Set<RecoveryStrategy>,
        history: List<RecoveryExperience>,
        nowMs: Long,
    ): StrategyRecommendation {
        val safeDefault = if (default in allowed) default else allowed.minOrNull() ?: default
        if (context.kind == OutageKind.SECURITY) {
            return StrategyRecommendation(safeDefault, "security failures are never adapted", 0.0, adapted = false)
        }
        if (!context.networkAvailable) {
            return StrategyRecommendation(safeDefault, "no network: nothing to learn from", 0.0, adapted = false)
        }
        val candidates = RecoveryStrategy.entries.filter { it in allowed } // fixed order = deterministic ties
        val estimates = candidates.associateWith { estimate(history, context, it, nowMs) }
        // Learning mode: bounded, deterministic exploration of the least-evidenced strategy, measured
        // with the same aged evidence the decision uses (so it never stops just short of adapting).
        if (explorationPerStrategy > 0) {
            val explore = maxOf(explorationPerStrategy.toDouble(), minEvidence)
            val next = candidates.filter { estimates.getValue(it).n < explore }.minByOrNull { estimates.getValue(it).n }
            if (next != null) {
                return StrategyRecommendation(next, "gathering evidence (%.1f weighted)".format(estimates.getValue(next).n), 0.0, adapted = false)
            }
        }
        val defaultEstimate = estimates.getValue(safeDefault)
        val defaultUpper = defaultEstimate.mean(priorSuccesses, priorFailures) + z * defaultEstimate.std(priorSuccesses, priorFailures)
        val best = candidates
            .filter { estimates.getValue(it).n >= minEvidence }
            .maxByOrNull { lower(estimates.getValue(it)) }
        if (best == null || best == safeDefault || lower(estimates.getValue(best)) <= defaultUpper) {
            return StrategyRecommendation(safeDefault, "default: no strategy is clearly better yet", lower(defaultEstimate), adapted = false)
        }
        val e = estimates.getValue(best)
        return StrategyRecommendation(best, "clearly better than the default in ${"%.1f".format(e.n)} weighted episodes", lower(e), adapted = true)
    }

    private fun lower(e: Estimate): Double = (e.mean(priorSuccesses, priorFailures) - z * e.std(priorSuccesses, priorFailures)).coerceAtLeast(0.0)
}
