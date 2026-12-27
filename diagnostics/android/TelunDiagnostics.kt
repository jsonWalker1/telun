package dev.telun.android

import android.content.Context
import android.os.Build
import org.json.JSONArray
import org.json.JSONObject
import java.time.Instant

internal data class DiagnosticEvent(
    val timestamp: String,
    val category: String,
    val event: String,
    val outcome: String,
    /** 8-character device id prefix, when the event concerns one peer (schema 2). */
    val peer: String? = null,
    val durationMs: Long? = null,
    val attempts: Int? = null,
    // PERSISTENT DIAGNOSTICS V1 (schema 3): correlation fields.
    /** Monotonic milliseconds (elapsedRealtime in the app: includes deep sleep); only comparable within one [run]. */
    val monoMs: Long? = null,
    /** Order of this event within its run. */
    val seq: Long = 0,
    /** Attempt journal number of an outgoing attempt; absent when the event cannot be tied to one. */
    val attempt: Int? = null,
    /** 8-hex pseudonym of the session id (equal on both peers); absent when unknown. */
    val session: String? = null,
    /** "observed" (it happened) or "prediction" (retry shadow: what a candidate policy would do). */
    val kind: String = KIND_OBSERVED,
    /** Extra categorical / numeric facts (tokens, numbers, booleans only). */
    val data: Map<String, Any> = emptyMap(),
) {
    fun toJson(run: String?): JSONObject = JSONObject().apply {
        put("v", 1)
        put("ts", timestamp)
        monoMs?.let { put("mono", it) }
        run?.let { put("run", it) }
        put("seq", seq)
        put("cat", category)
        put("ev", event)
        put("out", outcome)
        put("kind", kind)
        peer?.let { put("peer", it) }
        attempt?.let { put("attempt", it) }
        session?.let { put("session", it) }
        durationMs?.let { put("durationMs", it) }
        attempts?.let { put("attempts", it) }
        if (data.isNotEmpty()) put("data", JSONObject().apply { data.forEach { (k, v) -> put(k, v) } })
    }

    companion object {
        const val KIND_OBSERVED = "observed"
        const val KIND_PREDICTION = "prediction"
    }
}

/** One peer's connectivity, as exported (schema 2). Ids are 8-character prefixes; no addresses. */
internal data class PeerLinkReport(
    val deviceId: String,
    val state: String,
    val lastReceivedAgeMs: Long?,
    val reconnectAttempts: Int,
    val link: LinkOutageTracker.PeerLink?,
    val lastOutage: OutageSummary?,
) {
    fun toJson(): JSONObject = JSONObject()
        .put("peer", deviceId.take(8))
        .put("state", state)
        .put("reconnectAttempts", reconnectAttempts)
        .apply {
            lastReceivedAgeMs?.let { put("lastReceivedAgeMs", it) }
            link?.lastDisconnect?.let { (reason, at) -> put("lastDisconnect", JSONObject().put("reason", reason.token).put("at", at)) }
            link?.lastConnect?.let { (reason, at) ->
                put("lastConnect", JSONObject().put("result", reason?.token ?: "ok").put("at", at))
            }
            link?.open?.let { put("openOutage", it.toJson()) }
            lastOutage?.let { put("lastOutage", it.toJson()) }
        }
}

/**
 * Bounded in-memory ring of diagnostic events plus (PERSISTENT DIAGNOSTICS V1) an optional
 * persistent JSONL log. Recording never blocks on the disk and never throws.
 */
internal class TelunDiagnostics(
    private val limit: Int = 200,
    private val log: DiagnosticLog? = null,
    /** Monotonic clock; the app passes elapsedRealtime (includes deep sleep). */
    private val mono: () -> Long = { System.nanoTime() / 1_000_000 },
    /** Identifies this process run in every persisted line. */
    val runId: String = newRunId(),
) {
    private val events = ArrayDeque<DiagnosticEvent>()
    private var seq = 0L
    /** Per-attempt events of a peer that stays unreachable are summarised, not all written. */
    private val attemptNoise = AttemptNoiseFilter()

    /** R3a: every event ever recorded by this process (the ring keeps only the last [limit]). */
    @Volatile var recordedTotal: Long = 0
        private set

    init {
        // A storage failure is itself diagnosable: kept in memory (and on disk if it recovers).
        log?.onFirstError = { error -> record("diagnostics", "store_error", error) }
    }

    @Synchronized fun record(
        category: String,
        event: String,
        outcome: String = "ok",
        peer: String? = null,
        durationMs: Long? = null,
        attempts: Int? = null,
        attempt: Int? = null,
        session: String? = null,
        kind: String = DiagnosticEvent.KIND_OBSERVED,
        data: Map<String, Any?> = emptyMap(),
    ) {
        val nowMs = runCatching(mono).getOrDefault(0L)
        val noise = attemptNoise.offer(category, event, peer?.take(8), nowMs)
        noise.summaries.forEach(::recordSuppressed)
        if (!noise.write) return
        val entry = runCatching {
            DiagnosticEvent(
                Instant.now().toString(), token(category), token(event), token(outcome),
                peer?.take(8)?.let(::token), durationMs, attempts,
                monoMs = runCatching(mono).getOrNull(), seq = ++seq, attempt = attempt,
                session = session?.let(::token), kind = token(kind),
                data = data.mapNotNull { (key, value) -> safeValue(value)?.let { key.replace(KEY_UNSAFE, "_").take(40) to it } }.toMap(),
            )
        }.getOrNull() ?: return
        events.addLast(entry)
        recordedTotal++
        while (events.size > limit) events.removeFirst()
        log?.let { runCatching { it.append(entry.toJson(runId), incident = isIncident(entry.category, entry.event)) } }
    }

    private fun recordSuppressed(summary: AttemptNoiseFilter.Summary) = record(
        "diagnostics", "attempts_suppressed", summary.reason, peer = summary.peer, durationMs = summary.spanMs,
        attempts = summary.attempts, data = summary.counts + ("suppressed" to summary.suppressed),
    )

    /** App pause: summaries of everything suppressed so far are written now. */
    @Synchronized fun flushSuppressedAttempts() =
        attemptNoise.flushAll(runCatching(mono).getOrDefault(0L)).forEach(::recordSuppressed)

    /** CONNECTIVITY DIAGNOSTICS V1: one entry per outage event (see LinkOutageTracker). */
    fun record(event: LinkEvent) = when (event) {
        is LinkEvent.OutageStarted -> record("link", "outage_started", event.reason.token, peer = event.deviceId)
        is LinkEvent.ConnectFailed ->
            record("link", "connect_failed", event.result.token, peer = event.deviceId, attempts = event.attempts)
        is LinkEvent.Recovered ->
            record("link", "recovered", "ok", peer = event.deviceId, durationMs = event.durationMs, attempts = event.attempts)
    }

    /**
     * App start: records this run and how the previous one ended (its last persisted event). An
     * Android process is usually killed without a callback, so "ended_without_stop" is normal there.
     */
    fun recordStart(appVersion: String, platformVersion: String, extra: Map<String, Any?> = emptyMap()) {
        val previous = log?.previousRun
        record(
            "app", "started", "ok",
            data = mapOf(
                "appVersion" to appVersion,
                "platformVersion" to platformVersion,
                "previousRun" to previous?.optString("run")?.takeIf(String::isNotEmpty),
                "previousRunEnd" to when {
                    log == null -> "unknown"
                    previous == null -> "no_history"
                    previous.optString("cat") == "app" && previous.optString("ev") == "stopped" -> "stopped"
                    else -> "ended_without_stop"
                },
                "previousRunLastEventAtMs" to previous?.optString("ts")?.let { runCatching { Instant.parse(it).toEpochMilli() }.getOrNull() },
            ) + extra,
        )
    }

    @Synchronized fun snapshot(): List<DiagnosticEvent> = events.toList()

    fun report(
        context: Context,
        connectionState: String,
        transfers: Collection<FileTransferState>,
        localFeatures: Map<TelunFeature, Boolean>,
        remoteFeatures: Map<TelunFeature, Boolean>,
        peers: List<PeerLinkReport> = emptyList(),
        retryShadow: JSONObject? = null,
        reachability: List<PeerReachability> = emptyList(),
    ): String {
        val version = runCatching {
            context.packageManager.getPackageInfo(context.packageName, 0).versionName
        }.getOrNull() ?: "unknown"
        return JSONObject().apply {
            put("schemaVersion", 3)
            put("generatedAt", Instant.now().toString())
            put("appVersion", version)
            put("platform", "android")
            put("osApi", Build.VERSION.SDK_INT)
            put("runId", runId)
            put("connectionState", token(connectionState))
            put("activeTransferCount", transfers.count(FileTransferState::active))
            put("historyCount", transfers.count { !it.active })
            put("localFeatures", featureObject(localFeatures))
            put("remoteFeatures", featureObject(remoteFeatures))
            put("peers", peersJson(peers))
            put("reachability", JSONArray().apply { reachability.forEach { put(it.toJson()) } })
            retryShadow?.let { put("retryShadow", it) }
            put("events", eventsJson())
            put("persistentLog", persistentLogJson())
        }.toString(2)
    }

    /** The persistent history (all runs still on disk) with its metadata; never throws. */
    fun persistentLogJson(): JSONObject = runCatching {
        val log = log ?: return JSONObject().put("available", false).put("reason", "not_configured")
        log.flush()
        val read = log.read()
        JSONObject()
            .put("available", !read.unreadable)
            .put("note", "events: every persisted event, oldest first; incidents: connectivity/session/network/power/lifecycle only, kept longer")
            .put("status", log.status(read))
            .put("history", JSONArray().apply { read.events.forEach(::put) })
            .put("incidents", JSONArray().apply { read.incidents.forEach(::put) })
    }.getOrElse { JSONObject().put("available", false).put("reason", "read_failed") }

    fun eventsJson(): JSONArray = JSONArray().apply {
        snapshot().forEach { event ->
            put(JSONObject().apply {
                put("timestamp", event.timestamp)
                put("category", event.category)
                put("event", event.event)
                put("outcome", event.outcome)
                event.peer?.let { put("peer", it) }
                event.durationMs?.let { put("durationMs", it) }
                event.attempts?.let { put("attempts", it) }
                event.monoMs?.let { put("mono", it) }
                put("seq", event.seq)
                put("kind", event.kind)
                event.attempt?.let { put("attempt", it) }
                event.session?.let { put("session", it) }
                if (event.data.isNotEmpty()) put("data", JSONObject().apply { event.data.forEach { (k, v) -> put(k, v) } })
            })
        }
    }

    fun peersJson(peers: List<PeerLinkReport>): JSONArray = JSONArray().apply { peers.forEach { put(it.toJson()) } }

    private fun featureObject(features: Map<TelunFeature, Boolean>) = JSONObject().apply {
        TelunFeature.entries.forEach { put(it.key, features[it] != false) }
    }

    private fun safeValue(value: Any?): Any? = when (value) {
        null -> null
        is Boolean, is Int, is Long -> value
        is Number -> value.toLong()
        is String -> token(value)
        is Enum<*> -> token(value.name)
        else -> null // only categorical facts are stored, never objects
    }

    companion object {
        /** Categories also written to the longer-kept incidents channel. */
        val INCIDENT_CATEGORIES = setOf("app", "link", "net", "power", "heartbeat", "session", "diagnostics", "discovery")

        /** Per-attempt noise stays out of incidents (link/connect_failed summarises failed attempts there). */
        private val NOT_INCIDENTS = setOf("session/ended_before_auth")

        fun isIncident(category: String, event: String): Boolean =
            (category in INCIDENT_CATEGORIES && "$category/$event" !in NOT_INCIDENTS) || "$category/$event" in EXTRA_INCIDENTS

        /** Reconnect decisions that explain a stall (recorded only when the reason changes). */
        private val EXTRA_INCIDENTS = setOf(
            "reconnect/skipped", "reconnect/stopped",
            // BLE transport: link losses and refusals; per-attempt progress stays in events.
            "ble/link_lost", "ble/peer_rejected", "ble/auth_failed", "ble/auth_timeout", "ble/transport_error",
        )

        fun newRunId(): String = (1..8).map { "0123456789abcdef"[kotlin.random.Random.nextInt(16)] }.joinToString("")

        private val KEY_UNSAFE = Regex("[^A-Za-z0-9_]")
        private val ipv4 = Regex("""\d{1,3}(\.\d{1,3}){3}""")
        /** "::" (compressed, e.g. fe80::1) or a full 8-group address; a clock time like 11:44:53 is not one. */
        private val ipv6 = Regex("""::|([0-9a-fA-F]{1,4}:){7}[0-9a-fA-F]{1,4}""")

        /**
         * A short lowercase token. Values that contain an address or a .local hostname are
         * replaced by "redacted": addresses never reach the persistent log or an export.
         */
        fun token(value: String): String {
            if (ipv4.containsMatchIn(value) || ipv6.containsMatchIn(value) || value.contains(".local", ignoreCase = true)) return "redacted"
            return value.lowercase().replace(Regex("[^a-z0-9_.-]"), "_").take(64)
        }
    }
}
