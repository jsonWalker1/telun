package dev.telun.android

import org.json.JSONArray
import org.json.JSONObject

// R3a ADAPTIVE RETRY POLICY - SHADOW MODE
//
// A candidate retry policy evaluated next to the real reconnect logic. It only PREDICTS: nothing
// here starts, delays, cancels or reorders a connection attempt, and no verdict is ever read back by
// the connection code. Real attempts and outcomes keep coming from the existing code paths; what
// this file records is labelled "shadow" (diagnostic events) or "predicted" (export) so it can never
// be mistaken for an executed action. Same semantics as macOS RetryShadow.swift.

/** Why an attempt failed, as far as the evidence goes. A timeout is not proof the peer is off. */
internal enum class RetryFailureClass {
    /** Timeout or host/network unreachable: the peer did not answer on the route we used. */
    UNREACHABLE,
    /** The peer's host answered but refused the port. */
    REFUSED,
    /** Confirmed: the peer presented a different key than the one pinned for its deviceId. */
    IDENTITY_MISMATCH,
    /** Authentication or handshake failed without proof of an identity change. */
    AUTH_UNCLEAR,
    PROTOCOL,
    /** This device failed (listener, local I/O): says nothing about the peer. */
    LOCAL,
    /** Closed, reset, read/write error or no classification: treated like UNREACHABLE. */
    UNKNOWN;

    val token: String get() = name.lowercase()
}

internal fun retryFailureClass(reason: LinkReason, identityMismatch: Boolean): RetryFailureClass = when (reason) {
    LinkReason.CONNECT_TIMEOUT, LinkReason.HOST_UNREACHABLE, LinkReason.NETWORK_UNREACHABLE -> RetryFailureClass.UNREACHABLE
    LinkReason.CONNECTION_REFUSED -> RetryFailureClass.REFUSED
    LinkReason.AUTH_ERROR -> if (identityMismatch) RetryFailureClass.IDENTITY_MISMATCH else RetryFailureClass.AUTH_UNCLEAR
    LinkReason.HANDSHAKE_TIMEOUT -> RetryFailureClass.AUTH_UNCLEAR
    LinkReason.PROTOCOL_ERROR -> RetryFailureClass.PROTOCOL
    LinkReason.LOCAL_ERROR -> RetryFailureClass.LOCAL
    LinkReason.HEARTBEAT, LinkReason.NETWORK_LOST, LinkReason.PEER_CLOSED, LinkReason.READ_WRITE_ERROR, LinkReason.PEER_ASLEEP,
    LinkReason.UNKNOWN -> RetryFailureClass.UNKNOWN
}

/** What started a real attempt, or a significant event that may justify retrying earlier. */
internal enum class RetryTrigger {
    APP_START, PRESENCE, SESSION_LOST, BACKOFF, USER,
    /** The default network became available (Android only; macOS has no path observation yet). */
    NETWORK;

    val token: String get() = name.lowercase()
}

internal data class RetryPolicyConfig(
    /** UNREACHABLE / UNKNOWN / AUTH_UNCLEAR failures in a burst before deferring (candidates 5 and 10). */
    val burstLimit: Int,
    val refusedBurst: Int = maxOf(2, burstLimit / 2),
    val protocolBurst: Int = 3,
    /** Failures allowed after a significant event resumes a deferred peer. */
    val miniBurst: Int = 3,
    val probeFirstHourMs: Long = 5 * 60_000L,
    val probeLaterMs: Long = 15 * 60_000L,
    val protocolProbeMs: Long = 30 * 60_000L,
    /** Probe intervals vary by +/- this fraction (jitter against synchronised retries). */
    val jitterFraction: Double = 0.2,
    val triggerCoalesceMs: Long = 30_000L,
    val userMinIntervalMs: Long = 5_000L,
) {
    val name: String get() = "l$burstLimit"

    fun burstFor(failureClass: RetryFailureClass): Int = when (failureClass) {
        RetryFailureClass.REFUSED -> refusedBurst
        RetryFailureClass.PROTOCOL -> protocolBurst
        else -> burstLimit
    }

    companion object {
        val CANDIDATES = listOf(RetryPolicyConfig(burstLimit = 5), RetryPolicyConfig(burstLimit = 10))
    }
}

internal enum class ShadowMode {
    /** Nothing failing (connected, or nothing known yet). */
    IDLE,
    /** Failing, within the burst: every attempt allowed. */
    BURST,
    /** Burst exhausted without improvement: only probes and significant events allowed. */
    DEFERRED,
    /** Confirmed identity mismatch: only an explicit user request allowed. */
    BLOCKED;

    val token: String get() = name.lowercase()
}

internal data class ShadowPeerState(
    val mode: ShadowMode = ShadowMode.IDLE,
    /** Consecutive failed attempts since the last ACTIVE session. */
    val failures: Int = 0,
    /** Failures in the current burst. */
    val burstFailures: Int = 0,
    /** Burst size override (mini-burst after an event); null = the failure class's burst. */
    val burstCap: Int? = null,
    val lastClass: RetryFailureClass? = null,
    val deferredSinceMs: Long? = null,
    val nextProbeAtMs: Long? = null,
    val lastTriggerAtMs: Long? = null,
    val lastUserAtMs: Long? = null,
    /** One attempt allowed after an app restart in DEFERRED (never assumes the peer is back). */
    val restartGrant: Boolean = false,
) {
    fun toJson(): JSONObject = JSONObject()
        .put("mode", mode.token)
        .put("failures", failures)
        .put("burstFailures", burstFailures)
        .apply {
            burstCap?.let { put("burstCap", it) }
            lastClass?.let { put("lastClass", it.token) }
            deferredSinceMs?.let { put("deferredSince", it) }
            nextProbeAtMs?.let { put("nextProbeAt", it) }
        }

    companion object {
        /** Restores what a restart must keep; trigger/user timestamps start fresh. */
        fun fromJson(value: String): ShadowPeerState? = runCatching {
            val json = JSONObject(value)
            ShadowPeerState(
                mode = ShadowMode.entries.firstOrNull { it.token == json.getString("mode") } ?: return null,
                failures = json.optInt("failures", 0),
                burstFailures = json.optInt("burstFailures", 0),
                burstCap = if (json.has("burstCap")) json.getInt("burstCap") else null,
                lastClass = RetryFailureClass.entries.firstOrNull { it.token == json.optString("lastClass") },
                deferredSinceMs = if (json.has("deferredSince")) json.getLong("deferredSince") else null,
                nextProbeAtMs = if (json.has("nextProbeAt")) json.getLong("nextProbeAt") else null,
            )
        }.getOrNull()
    }
}

internal sealed interface RetryInput {
    /** An established (authenticated) session of this peer ended. */
    data object SessionLost : RetryInput
    data class AttemptStarted(val trigger: RetryTrigger) : RetryInput
    data class AttemptFailed(val failureClass: RetryFailureClass) : RetryInput
    /** Authenticated session AND the first message after authentication (evidence of traffic). */
    data object Active : RetryInput
    /** A significant event (presence change, network) that may justify retrying early. */
    data class Event(val trigger: RetryTrigger) : RetryInput
    /** The app process started with this persisted state. */
    data object Restarted : RetryInput
}

/** The policy's verdict on a REAL attempt that is happening anyway. */
internal enum class ShadowVerdict { ALLOW, DEFER, NONE }

internal enum class ShadowTransition { BURST_STARTED, DEFERRED, BLOCKED, RESUMED, COALESCED, RESET }

internal data class RetryStep(val state: ShadowPeerState, val verdict: ShadowVerdict, val transition: ShadowTransition?)

/** The candidate policy as one pure function: no clock, no randomness, no I/O of its own. */
internal object ShadowRetryPolicy {
    /** [jitter] in [-1, 1], supplied by the caller (deterministic in tests). */
    fun step(config: RetryPolicyConfig, state: ShadowPeerState, input: RetryInput, nowMs: Long, jitter: Double): RetryStep =
        when (input) {
            RetryInput.SessionLost ->
                RetryStep(ShadowPeerState(mode = ShadowMode.BURST), ShadowVerdict.NONE, ShadowTransition.BURST_STARTED)
            is RetryInput.AttemptStarted -> attempt(config, state, input.trigger, nowMs, jitter)
            is RetryInput.AttemptFailed -> failed(config, state, input.failureClass, nowMs, jitter)
            RetryInput.Active ->
                if (state.mode == ShadowMode.IDLE && state.failures == 0) RetryStep(state, ShadowVerdict.NONE, null)
                else RetryStep(ShadowPeerState(), ShadowVerdict.NONE, ShadowTransition.RESET)
            is RetryInput.Event -> event(config, state, nowMs)
            RetryInput.Restarted -> RetryStep(
                state.copy(restartGrant = state.mode == ShadowMode.DEFERRED, lastTriggerAtMs = null, lastUserAtMs = null),
                ShadowVerdict.NONE,
                null,
            )
        }

    private fun attempt(config: RetryPolicyConfig, state: ShadowPeerState, trigger: RetryTrigger, nowMs: Long, jitter: Double): RetryStep {
        if (trigger == RetryTrigger.USER) {
            val last = state.lastUserAtMs
            if (last != null && nowMs - last < config.userMinIntervalMs) return RetryStep(state, ShadowVerdict.DEFER, null)
            val resumes = state.mode == ShadowMode.DEFERRED || state.mode == ShadowMode.BLOCKED
            val next = if (resumes) {
                state.copy(mode = ShadowMode.BURST, burstFailures = 0, burstCap = null, lastUserAtMs = nowMs, restartGrant = false)
            } else {
                state.copy(lastUserAtMs = nowMs)
            }
            return RetryStep(next, ShadowVerdict.ALLOW, if (resumes) ShadowTransition.RESUMED else null)
        }
        return when (state.mode) {
            ShadowMode.IDLE, ShadowMode.BURST -> RetryStep(state, ShadowVerdict.ALLOW, null)
            ShadowMode.BLOCKED -> RetryStep(state, ShadowVerdict.DEFER, null)
            ShadowMode.DEFERRED -> when {
                state.restartGrant -> RetryStep(state.copy(restartGrant = false), ShadowVerdict.ALLOW, null)
                state.nextProbeAtMs == null || nowMs >= state.nextProbeAtMs ->
                    RetryStep(state.copy(nextProbeAtMs = nowMs + probeInterval(config, state, nowMs, jitter)), ShadowVerdict.ALLOW, null)
                else -> RetryStep(state, ShadowVerdict.DEFER, null)
            }
        }
    }

    private fun failed(config: RetryPolicyConfig, state: ShadowPeerState, failureClass: RetryFailureClass, nowMs: Long, jitter: Double): RetryStep {
        if (failureClass == RetryFailureClass.LOCAL) return RetryStep(state, ShadowVerdict.NONE, null)
        if (failureClass == RetryFailureClass.IDENTITY_MISMATCH) {
            val next = state.copy(
                mode = ShadowMode.BLOCKED, failures = state.failures + 1, burstFailures = 0, burstCap = null,
                lastClass = failureClass, nextProbeAtMs = null, restartGrant = false,
            )
            return RetryStep(next, ShadowVerdict.NONE, if (state.mode == ShadowMode.BLOCKED) null else ShadowTransition.BLOCKED)
        }
        val counted = state.copy(failures = state.failures + 1, lastClass = failureClass)
        return when (state.mode) {
            ShadowMode.BLOCKED, ShadowMode.DEFERRED -> RetryStep(counted, ShadowVerdict.NONE, null)
            ShadowMode.IDLE, ShadowMode.BURST -> {
                val burstFailures = state.burstFailures + 1
                val cap = state.burstCap ?: config.burstFor(failureClass)
                if (burstFailures < cap) {
                    RetryStep(counted.copy(mode = ShadowMode.BURST, burstFailures = burstFailures), ShadowVerdict.NONE, null)
                } else {
                    val since = state.deferredSinceMs ?: nowMs
                    val deferred = counted.copy(mode = ShadowMode.DEFERRED, burstFailures = 0, burstCap = null, deferredSinceMs = since)
                    RetryStep(
                        deferred.copy(nextProbeAtMs = nowMs + probeInterval(config, deferred, nowMs, jitter)),
                        ShadowVerdict.NONE,
                        ShadowTransition.DEFERRED,
                    )
                }
            }
        }
    }

    private fun event(config: RetryPolicyConfig, state: ShadowPeerState, nowMs: Long): RetryStep {
        if (state.mode != ShadowMode.DEFERRED) return RetryStep(state, ShadowVerdict.NONE, null)
        val last = state.lastTriggerAtMs
        if (last != null && nowMs - last < config.triggerCoalesceMs) return RetryStep(state, ShadowVerdict.NONE, ShadowTransition.COALESCED)
        val next = state.copy(mode = ShadowMode.BURST, burstFailures = 0, burstCap = config.miniBurst, lastTriggerAtMs = nowMs)
        return RetryStep(next, ShadowVerdict.NONE, ShadowTransition.RESUMED)
    }

    fun probeInterval(config: RetryPolicyConfig, state: ShadowPeerState, nowMs: Long, jitter: Double): Long {
        val base = when {
            state.lastClass == RetryFailureClass.PROTOCOL -> config.protocolProbeMs
            nowMs - (state.deferredSinceMs ?: nowMs) < 60 * 60_000L -> config.probeFirstHourMs
            else -> config.probeLaterMs
        }
        return (base * (1.0 + config.jitterFraction * jitter.coerceIn(-1.0, 1.0))).toLong()
    }
}

/** Route evidence of an established connection outranks evidence gathered while it was attempted. */
internal fun routeShouldReplace(current: AttemptRoute?, candidate: AttemptRoute): Boolean {
    val unevidenced = setOf("unknown", "no_path")
    return when {
        current == null || current.type in unevidenced -> true
        candidate.type in unevidenced -> false
        else -> candidate.evidence in setOf("socket_local_address", "connected_path")
    }
}

/** Attempts kept per peer in the in-memory journal (oldest dropped first). */
internal const val ATTEMPT_JOURNAL_LIMIT = 50

/** Persisted shadow state per (variant, peer); written only when the mode changes. */
internal interface ShadowStore {
    fun all(): Map<String, String>
    fun save(key: String, value: String)
    fun remove(key: String)
}

/** Counts persistent diagnostic writes (attempts and failures) without changing what is written. */
internal class DiagnosticWriteCounter {
    @Volatile var writes: Long = 0; private set
    @Volatile var failures: Long = 0; private set

    @Synchronized fun <T> count(write: () -> T): T {
        writes++
        return runCatching(write).getOrElse {
            failures++
            throw it
        }
    }
}

/** The OutageStore with its writes counted (R3a measures today's write volume). */
internal class CountingOutageStore(private val delegate: OutageStore, private val counter: DiagnosticWriteCounter) : OutageStore {
    override fun all(): Map<String, String> = delegate.all()
    override fun save(deviceId: String, summary: String) = counter.count { delegate.save(deviceId, summary) }
    override fun remove(deviceId: String) = counter.count { delegate.remove(deviceId) }
}

internal class SharedPreferencesShadowStore(context: android.content.Context) : ShadowStore {
    private val preferences = context.getSharedPreferences("telun.diagnostics", android.content.Context.MODE_PRIVATE)

    override fun all(): Map<String, String> = preferences.all.mapNotNull { (key, value) ->
        if (key.startsWith(KEY_PREFIX) && value is String) key.removePrefix(KEY_PREFIX) to value else null
    }.toMap()

    override fun save(key: String, value: String) {
        preferences.edit().putString(KEY_PREFIX + key, value).apply()
    }

    override fun remove(key: String) {
        preferences.edit().remove(KEY_PREFIX + key).apply()
    }

    private companion object {
        const val KEY_PREFIX = "shadow."
    }
}

/** One attempt as written to the persistent log (categories and numbers only). */
internal data class AttemptLogEntry(
    val peer: String,
    val event: String,
    val n: Int,
    val result: String,
    val session: String?,
    val durationMs: Long,
    val facts: Map<String, Any?>,
)

/**
 * Feeds real observations to every candidate policy and keeps the comparison. Never throws:
 * a shadow failure must not reach the connection code. Records a diagnostics event only when a
 * candidate changes mode (deferred / blocked / resumed / reset), never per repeated failure.
 */
internal class RetryShadow(
    private val store: ShadowStore,
    private val writes: DiagnosticWriteCounter,
    private val diagnosticsTotal: () -> Long,
    private val record: (event: String, outcome: String, peer: String, attempts: Int?) -> Unit,
    private val now: () -> Long = System::currentTimeMillis,
    private val jitter: () -> Double = { kotlin.random.Random.nextDouble(-1.0, 1.0) },
    private val configs: List<RetryPolicyConfig> = RetryPolicyConfig.CANDIDATES,
    /** Monotonic clock for attempt durations (elapsedRealtime in the app, a fake in tests). */
    private val mono: () -> Long = { android.os.SystemClock.elapsedRealtime() },
    private val journalLimit: Int = ATTEMPT_JOURNAL_LIMIT,
    /**
     * PERSISTENT DIAGNOSTICS V1: called once when an attempt gets its final result ("finished")
     * and again if route evidence arrives after it ("route"). Observed facts only - predictions
     * stay in the shadow report.
     */
    private val onAttempt: ((AttemptLogEntry) -> Unit)? = null,
) {
    /**
     * One real outgoing attempt (ATTEMPT JOURNAL). Stages are set only from observed events;
     * [result] stays null (exported as "pending") until a final outcome is observed, so an attempt
     * cut short by a process end is never reported as successful.
     */
    private class AttemptRecord(
        val n: Int,
        val trigger: RetryTrigger,
        val startedAtMs: Long,
        val startedMono: Long,
        val endpointKind: String,
        val endpointIndex: Int?,
        val endpointCount: Int?,
        val predicted: Map<String, ShadowVerdict>,
    ) {
        var network: AttemptNetwork? = null
        var route: AttemptRoute? = null
        var transportMono: Long? = null
        var authenticatedMono: Long? = null
        var activeMono: Long? = null
        var endedMono: Long? = null
        var endedAtMs: Long? = null
        var result: String? = null
        var failureClass: RetryFailureClass? = null
        var reason: LinkReason? = null
        var session: String? = null
    }

    /** Real, observed counts per peer (identical for every candidate). */
    private class Actual {
        var attempts = 0
        val attemptsByTrigger = mutableMapOf<RetryTrigger, Int>()
        var failures = 0
        val failuresByClass = mutableMapOf<RetryFailureClass, Int>()
        var sessionsLost = 0
        var activeRecoveries = 0
        var incidentStartMs: Long? = null
        var lastTimeToActiveMs: Long? = null
        var incidentEventsAtStart = 0L
        var incidentWritesAtStart = 0L
        var lastIncidentEvents: Long? = null
        var lastIncidentWrites: Long? = null
        var significantEvents = mutableMapOf<RetryTrigger, Int>()
    }

    /** One candidate's predictions for one peer. */
    private class Predicted {
        var state = ShadowPeerState()
        var allow = 0
        var defer = 0
        val transitions = mutableMapOf<ShadowTransition, Int>()
        var deferredMs = 0L
        var modeSinceMs: Long? = null
    }

    private val actual = mutableMapOf<String, Actual>()
    private val predicted = mutableMapOf<String, MutableMap<String, Predicted>>()
    private val presence = mutableMapOf<String, Int>()
    private val journals = mutableMapOf<String, ArrayDeque<AttemptRecord>>()
    private var attemptSeq = 0
    private var localFaults = 0
    private var storeFailures = 0

    init {
        guard {
            val restored = runCatching { store.all() }.getOrElse { storeFailures++; emptyMap() }
            restored.forEach { (key, value) ->
                val variant = key.substringBefore('.')
                val peer = key.substringAfter('.', "")
                val config = configs.firstOrNull { it.name == variant } ?: return@forEach
                val state = ShadowPeerState.fromJson(value) ?: return@forEach
                val p = predictedFor(peer, config)
                p.state = ShadowRetryPolicy.step(config, state, RetryInput.Restarted, now(), 0.0).state
                p.modeSinceMs = now()
            }
        }
    }

    @Synchronized fun sessionLost(peer: String) = guard {
        val a = actualFor(peer)
        a.sessionsLost++
        startIncident(a)
        apply(peer, RetryInput.SessionLost)
    }

    /** A real attempt started. Returns its journal number (null if it could not be recorded). */
    @Synchronized fun attemptStarted(
        peer: String,
        trigger: RetryTrigger,
        endpointKind: String = "unknown",
        endpointIndex: Int? = null,
        endpointCount: Int? = null,
    ): Int? = guarded {
        val a = actualFor(peer)
        a.attempts++
        a.attemptsByTrigger.merge(trigger, 1, Int::plus)
        val verdicts = apply(peer, RetryInput.AttemptStarted(trigger))
        val record = AttemptRecord(++attemptSeq, trigger, now(), mono(), endpointKind, endpointIndex, endpointCount, verdicts)
        val journal = journals.getOrPut(peer, ::ArrayDeque)
        journal.addLast(record)
        while (journal.size > journalLimit) journal.removeFirst()
        record.n
    }

    /** Network facts read right after the attempt started (in parallel; never delays the connect). */
    @Synchronized fun attemptNetwork(peer: String, attempt: Int?, network: AttemptNetwork) = guard {
        journalEntry(peer, attempt)?.network = network
    }

    /** TCP connection established (transport only - not authentication, not traffic). */
    @Synchronized fun attemptTransport(peer: String, attempt: Int?) = guard {
        journalEntry(peer, attempt)?.let { if (it.transportMono == null) it.transportMono = mono() }
    }

    /** The route evidence for an attempt, resolved after it (local address -> known network). */
    /**
     * Adds route evidence without overwriting the result. An evidenced route is kept unless the new
     * evidence comes from the established connection itself; "unknown"/"no_path" never replace it.
     */
    @Synchronized fun attemptRoute(peer: String, attempt: Int?, route: AttemptRoute) = guard {
        journalEntry(peer, attempt)?.let { r ->
            if (routeShouldReplace(r.route, route)) {
                r.route = route
                if (r.result != null) emit(peer, r, "route")
            }
        }
    }

    @Synchronized fun attemptAuthenticated(peer: String, attempt: Int?, session: String?) = guard {
        journalEntry(peer, attempt)?.let {
            if (it.authenticatedMono == null) it.authenticatedMono = mono()
            it.session = session
        }
    }

    /** Another session of this peer won (duplicate or displaced); this attempt ends without a result of its own. */
    @Synchronized fun attemptSuperseded(peer: String, attempt: Int?) = guard {
        journalEntry(peer, attempt)?.let { finish(peer, it, "superseded") }
    }

    /** An authenticated session of this attempt ended; "active" stays if traffic was already seen. */
    @Synchronized fun attemptEnded(peer: String, attempt: Int?) = guard {
        journalEntry(peer, attempt)?.let { finish(peer, it, if (it.authenticatedMono != null) "ended_without_traffic" else "ended") }
    }

    @Synchronized fun attemptFailed(peer: String, reason: LinkReason, identityMismatch: Boolean, attempt: Int? = null) = guard {
        val failureClass = retryFailureClass(reason, identityMismatch)
        val a = actualFor(peer)
        a.failures++
        a.failuresByClass.merge(failureClass, 1, Int::plus)
        startIncident(a)
        apply(peer, RetryInput.AttemptFailed(failureClass))
        journalEntry(peer, attempt)?.let {
            if (it.result == null) {
                it.failureClass = failureClass
                it.reason = reason
            }
            finish(peer, it, "failed")
        }
    }

    /** Authenticated session plus the first message after authentication. */
    @Synchronized fun active(peer: String, attempt: Int? = null) = guard {
        journalEntry(peer, attempt)?.let {
            if (it.activeMono == null) it.activeMono = mono()
            finish(peer, it, "active")
        }
        val a = actualFor(peer)
        a.incidentStartMs?.let { start ->
            a.activeRecoveries++
            a.lastTimeToActiveMs = now() - start
            a.lastIncidentEvents = diagnosticsTotal() - a.incidentEventsAtStart
            a.lastIncidentWrites = writes.writes - a.incidentWritesAtStart
            a.incidentStartMs = null
        }
        apply(peer, RetryInput.Active)
    }

    /** A significant event for every known peer (e.g. the default network became available). */
    @Synchronized fun event(trigger: RetryTrigger) = guard {
        (actual.keys + predicted.keys).forEach { peer ->
            actualFor(peer).significantEvents.merge(trigger, 1, Int::plus)
            apply(peer, RetryInput.Event(trigger))
        }
    }

    /** Discovery snapshot: a peer that appears or changes endpoints is a significant event for it. */
    @Synchronized fun presence(endpointsByPeer: Map<String, List<String>>) = guard {
        endpointsByPeer.forEach { (peer, endpoints) ->
            val signature = endpoints.sorted().hashCode()
            if (presence.put(peer, signature) != signature) {
                actualFor(peer).significantEvents.merge(RetryTrigger.PRESENCE, 1, Int::plus)
                apply(peer, RetryInput.Event(RetryTrigger.PRESENCE))
            }
        }
        (presence.keys - endpointsByPeer.keys).forEach(presence::remove)
    }

    @Synchronized fun localFault() = guard { localFaults++ }

    @Synchronized fun forget(peer: String) = guard {
        actual.remove(peer)
        journals.remove(peer)
        presence.remove(peer)
        predicted.remove(peer)
        configs.forEach { config -> runCatching { writes.count { store.remove("${config.name}.$peer") } }.onFailure { storeFailures++ } }
    }

    /** Export section: actual observations, predictions per candidate, comparison and estimates. */
    @Synchronized fun report(): JSONObject = runCatching {
        val peers = JSONArray()
        (actual.keys + predicted.keys).toSortedSet().forEach { peer ->
            val a = actual[peer] ?: Actual()
            val candidates = JSONObject()
            configs.forEach { config ->
                val p = predicted[peer]?.get(config.name) ?: Predicted()
                val estimate = JSONObject().apply {
                    put("note", "estimate: today's per-attempt event/write volume scaled to the predicted attempts")
                    put("attempts", p.allow)
                    val events = a.lastIncidentEvents
                    val writesUsed = a.lastIncidentWrites
                    if (events != null && a.attempts > 0) put("diagnosticEvents", events * p.allow / a.attempts)
                    if (writesUsed != null && a.attempts > 0) put("persistentWrites", writesUsed * p.allow / a.attempts)
                }
                candidates.put(config.name, JSONObject()
                    .put("mode", p.state.mode.token)
                    .put("consecutiveFailures", p.state.failures)
                    .put("wouldAllow", p.allow)
                    .put("wouldDefer", p.defer)
                    .put("deferredMs", p.deferredMs + openDeferredMs(p))
                    .put("transitions", JSONObject().apply { p.transitions.forEach { (t, n) -> put(t.name.lowercase(), n) } })
                    .put("comparison", JSONObject().put("attemptsAvoided", (a.attempts - p.allow).coerceAtLeast(0)))
                    .put("estimateIfEnforced", estimate))
            }
            peers.put(JSONObject()
                .put("peer", peer.take(8))
                .put("actual", JSONObject()
                    .put("attempts", a.attempts)
                    .put("attemptsByTrigger", JSONObject().apply { a.attemptsByTrigger.forEach { (t, n) -> put(t.token, n) } })
                    .put("failures", a.failures)
                    .put("failuresByClass", JSONObject().apply { a.failuresByClass.forEach { (c, n) -> put(c.token, n) } })
                    .put("sessionsLost", a.sessionsLost)
                    .put("activeRecoveries", a.activeRecoveries)
                    .put("significantEvents", JSONObject().apply { a.significantEvents.forEach { (t, n) -> put(t.token, n) } })
                    .apply {
                        a.incidentStartMs?.let { put("openIncidentSince", it) }
                        a.lastTimeToActiveMs?.let { put("lastTimeToActiveMs", it) }
                        a.lastIncidentEvents?.let { put("lastIncidentDiagnosticEvents", it) }
                        a.lastIncidentWrites?.let { put("lastIncidentPersistentWrites", it) }
                    })
                .put("predicted", candidates)
                .put("recentAttempts", journalJson(peer)))
        }
        JSONObject()
            .put("schema", 1)
            .put("mode", "shadow")
            .put("note", "predicted = what the candidate policy would have done; nothing predicted was executed")
            .put("candidates", JSONArray().apply { configs.forEach { put(it.name) } })
            .put("peers", peers)
            .put("totals", JSONObject()
                .put("diagnosticEventsRecorded", diagnosticsTotal())
                .put("persistentWrites", writes.writes)
                .put("persistentWriteFailures", writes.failures)
                .put("shadowStoreFailures", storeFailures)
                .put("localFaults", localFaults))
    }.getOrElse { JSONObject().put("schema", 1).put("mode", "shadow").put("error", "report_failed") }

    private fun journalEntry(peer: String, attempt: Int?): AttemptRecord? =
        attempt?.let { n -> journals[peer]?.lastOrNull { it.n == n } }

    /** Sets the first final result only; later events (e.g. route evidence) never change it. */
    private fun finish(peer: String, record: AttemptRecord, result: String) {
        if (record.result != null) return
        record.result = result
        record.endedMono = mono()
        record.endedAtMs = now()
        emit(peer, record, "finished")
    }

    private fun emit(peer: String, r: AttemptRecord, event: String) {
        val hook = onAttempt ?: return
        runCatching {
            hook(AttemptLogEntry(
                peer = peer, event = event, n = r.n, result = r.result ?: "pending", session = r.session,
                durationMs = (r.endedMono ?: mono()) - r.startedMono,
                // Route evidence that arrives after the result only adds the route.
                facts = if (event == "route") linkedMapOf("route" to r.route?.type, "routeEvidence" to r.route?.evidence) else linkedMapOf(
                    "trigger" to r.trigger.token,
                    "endpointKind" to r.endpointKind,
                    "endpointIndex" to r.endpointIndex,
                    "endpointCount" to r.endpointCount,
                    "defaultNetwork" to (r.network?.defaultNetwork ?: "unknown"),
                    "wifiAvailable" to (r.network?.wifiAvailable ?: "unknown"),
                    "endpointOnWifiSubnet" to (r.network?.endpointOnWifiSubnet ?: "unknown"),
                    "route" to (r.route?.type ?: "unknown"),
                    "routeEvidence" to (r.route?.evidence ?: "none"),
                    "transportMs" to r.transportMono?.let { it - r.startedMono },
                    "authenticatedMs" to r.authenticatedMono?.let { it - r.startedMono },
                    "activeMs" to r.activeMono?.let { it - r.startedMono },
                    "failure" to r.failureClass?.token,
                    "reason" to r.reason?.token,
                ),
            ))
        }
    }

    private fun journalJson(peer: String): JSONArray = JSONArray().apply {
        val nowMono = mono()
        journals[peer].orEmpty().forEach { r ->
            put(JSONObject()
                .put("n", r.n)
                .put("kind", "actual")
                .put("trigger", r.trigger.token)
                .put("startedAt", r.startedAtMs)
                .put("endpoint", JSONObject().put("kind", r.endpointKind).apply {
                    r.endpointIndex?.let { put("index", it) }
                    r.endpointCount?.let { put("count", it) }
                })
                .put("network", r.network?.let {
                    JSONObject().put("default", it.defaultNetwork).put("wifiAvailable", it.wifiAvailable)
                        .put("endpointOnWifiSubnet", it.endpointOnWifiSubnet)
                } ?: JSONObject().put("default", "unknown").put("wifiAvailable", "unknown").put("endpointOnWifiSubnet", "unknown"))
                .put("route", r.route?.let { JSONObject().put("type", it.type).put("evidence", it.evidence) }
                    ?: JSONObject().put("type", "unknown").put("evidence", "none"))
                .put("stages", JSONObject().apply {
                    r.transportMono?.let { put("transportMs", it - r.startedMono) }
                    r.authenticatedMono?.let { put("authenticatedMs", it - r.startedMono) }
                    r.activeMono?.let { put("activeMs", it - r.startedMono) }
                })
                .put("result", r.result ?: "pending")
                .apply {
                    r.failureClass?.let { put("failure", it.token) }
                    r.reason?.let { put("reason", it.token) }
                    r.session?.let { put("session", it) }
                    r.endedAtMs?.let { put("endedAt", it) }
                    put("durationMs", (r.endedMono ?: nowMono) - r.startedMono)
                    if (r.result == null) put("durationOpen", true)
                }
                .put("predicted", JSONObject().apply {
                    put("note", "what each candidate would have decided for this attempt; not executed")
                    r.predicted.forEach { (name, verdict) -> put(name, verdict.name.lowercase()) }
                }))
        }
    }

    private fun startIncident(a: Actual) {
        if (a.incidentStartMs != null) return
        a.incidentStartMs = now()
        a.incidentEventsAtStart = diagnosticsTotal()
        a.incidentWritesAtStart = writes.writes
    }

    private fun apply(peer: String, input: RetryInput): Map<String, ShadowVerdict> {
        val nowMs = now()
        val verdicts = mutableMapOf<String, ShadowVerdict>()
        configs.forEach { config ->
            val p = predictedFor(peer, config)
            val before = p.state
            val step = ShadowRetryPolicy.step(config, before, input, nowMs, jitter())
            verdicts[config.name] = step.verdict
            when (step.verdict) {
                ShadowVerdict.ALLOW -> p.allow++
                ShadowVerdict.DEFER -> p.defer++
                ShadowVerdict.NONE -> Unit
            }
            step.transition?.let { p.transitions.merge(it, 1, Int::plus) }
            if (step.state.mode != before.mode) {
                if (before.mode == ShadowMode.DEFERRED) p.modeSinceMs?.let { p.deferredMs += nowMs - it }
                p.modeSinceMs = nowMs
                persist(peer, config, step.state)
            }
            p.state = step.state
            when (step.transition) {
                ShadowTransition.DEFERRED, ShadowTransition.BLOCKED ->
                    record("${config.name}_${step.transition.name.lowercase()}", step.state.lastClass?.token ?: "unknown", peer, step.state.failures)
                ShadowTransition.RESUMED ->
                    record("${config.name}_resumed", (input as? RetryInput.Event)?.trigger?.token ?: "user", peer, step.state.failures)
                ShadowTransition.RESET -> if (before.failures > 0 || before.mode != ShadowMode.IDLE) {
                    record("${config.name}_reset", "active", peer, before.failures)
                }
                else -> Unit
            }
        }
        return verdicts
    }

    private fun persist(peer: String, config: RetryPolicyConfig, state: ShadowPeerState) {
        val key = "${config.name}.$peer"
        runCatching {
            writes.count { if (state.mode == ShadowMode.IDLE) store.remove(key) else store.save(key, state.toJson().toString()) }
        }.onFailure { storeFailures++ }
    }

    private fun openDeferredMs(p: Predicted): Long =
        if (p.state.mode == ShadowMode.DEFERRED) p.modeSinceMs?.let { now() - it } ?: 0 else 0

    private fun actualFor(peer: String) = actual.getOrPut(peer, ::Actual)

    private fun predictedFor(peer: String, config: RetryPolicyConfig) =
        predicted.getOrPut(peer, ::mutableMapOf).getOrPut(config.name, ::Predicted)

    private inline fun <T> guarded(block: () -> T): T? = try {
        block()
    } catch (_: Throwable) {
        null
    }

    private inline fun guard(block: () -> Unit) {
        try {
            block()
        } catch (_: Throwable) {
            // Shadow mode must never affect the connection code.
        }
    }
}
