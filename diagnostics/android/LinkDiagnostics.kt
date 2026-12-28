package dev.telun.android

import java.net.ConnectException
import java.net.NoRouteToHostException
import java.net.SocketTimeoutException
import org.json.JSONObject

// CONNECTIVITY DIAGNOSTICS V1
//
// Structured reasons for why a link to a peer failed or ended, and a per-peer record of each
// outage (start, failed reconnects, recovery). Diagnostics only: nothing here decides or changes
// connection behavior. Same vocabulary as the macOS LinkDiagnostics.swift.

/** Why a link failed or ended. UNKNOWN whenever the context does not prove a more specific cause. */
internal enum class LinkReason {
    HEARTBEAT, NETWORK_LOST, HOST_UNREACHABLE, NETWORK_UNREACHABLE, CONNECTION_REFUSED, CONNECT_TIMEOUT,
    PEER_CLOSED, READ_WRITE_ERROR, HANDSHAKE_TIMEOUT, PROTOCOL_ERROR, AUTH_ERROR, LOCAL_ERROR, UNKNOWN,
    /** PROD-63: the Mac said it goes to sleep; not an outage (no reconnect). */
    PEER_ASLEEP;

    val token: String get() = name.lowercase()

    companion object {
        fun fromToken(value: String?): LinkReason? = entries.firstOrNull { it.token == value }
    }
}

/**
 * A failed outgoing connect. The errno names come from the platform's own exception message
 * (Android's libcore reports e.g. "isConnected failed: EHOSTUNREACH (No route to host)"); anything
 * that is not clearly one of them stays UNKNOWN.
 */
internal fun classifyConnectFailure(error: Throwable): LinkReason {
    if (error is SocketTimeoutException) return LinkReason.CONNECT_TIMEOUT
    if (error is NoRouteToHostException) return LinkReason.HOST_UNREACHABLE
    val message = error.message.orEmpty()
    return when {
        "EHOSTUNREACH" in message -> LinkReason.HOST_UNREACHABLE
        "ENETUNREACH" in message -> LinkReason.NETWORK_UNREACHABLE
        "ECONNREFUSED" in message -> LinkReason.CONNECTION_REFUSED
        "ETIMEDOUT" in message -> LinkReason.CONNECT_TIMEOUT
        error is ConnectException && message.contains("Connection refused", ignoreCase = true) -> LinkReason.CONNECTION_REFUSED
        else -> LinkReason.UNKNOWN
    }
}

/** Why an established read loop ended: a clean end of stream is the peer closing; an oversized
 *  frame is the peer breaking the protocol; any other I/O error is a read/write failure. */
internal fun classifyReadLoopEnd(error: Throwable?): LinkReason = when (error) {
    null -> LinkReason.PEER_CLOSED
    is ProtocolFrameTooLargeException -> LinkReason.PROTOCOL_ERROR
    is java.nio.charset.CharacterCodingException -> LinkReason.PROTOCOL_ERROR
    is org.json.JSONException -> LinkReason.PROTOCOL_ERROR
    is java.io.IOException -> LinkReason.READ_WRITE_ERROR
    else -> LinkReason.UNKNOWN
}

internal enum class OutageResolution {
    OPEN, RECOVERED,
    /** The previous app process ended while this outage was still open (found on the next start). */
    APP_RESTARTED;

    val token: String get() = name.lowercase()
}

/** One outage of one peer: what ended the link, how many reconnects failed, how it ended. */
internal data class OutageSummary(
    val startedAtMs: Long,
    val reason: LinkReason,
    val attempts: Int,
    val lastResult: LinkReason?,
    val endedAtMs: Long?,
    val resolution: OutageResolution,
    /** The app process was restarted while this outage was open; it continued in the new process. */
    val restartedDuringOutage: Boolean = false,
) {
    /** Known only for an outage that recovered in the same process. */
    val durationMs: Long? get() = endedAtMs?.let { it - startedAtMs }

    fun toJson(): JSONObject = JSONObject()
        .put("startedAt", startedAtMs)
        .put("reason", reason.token)
        .put("attempts", attempts)
        .put("resolution", resolution.token)
        .apply {
            lastResult?.let { put("lastResult", it.token) }
            endedAtMs?.let { put("endedAt", it) }
            durationMs?.let { put("durationMs", it) }
            if (restartedDuringOutage) put("restartedDuringOutage", true)
        }

    companion object {
        fun fromJson(value: String): OutageSummary? = runCatching {
            val json = JSONObject(value)
            OutageSummary(
                startedAtMs = json.getLong("startedAt"),
                reason = LinkReason.fromToken(json.getString("reason")) ?: LinkReason.UNKNOWN,
                attempts = json.optInt("attempts", 0),
                lastResult = LinkReason.fromToken(json.optString("lastResult").takeIf { json.has("lastResult") }),
                endedAtMs = if (json.has("endedAt")) json.getLong("endedAt") else null,
                resolution = OutageResolution.entries.firstOrNull { it.token == json.getString("resolution") }
                    ?: OutageResolution.OPEN,
                restartedDuringOutage = json.optBoolean("restartedDuringOutage", false),
            )
        }.getOrNull()
    }
}

/** Where the last outage per peer is kept so it survives an app restart (SharedPreferences in the app). */
internal interface OutageStore {
    fun all(): Map<String, String>
    fun save(deviceId: String, summary: String)
    fun remove(deviceId: String)
}

/** A link event worth one diagnostics entry (never one per heartbeat or per identical retry). */
internal sealed interface LinkEvent {
    val deviceId: String
    data class OutageStarted(override val deviceId: String, val reason: LinkReason) : LinkEvent
    data class ConnectFailed(override val deviceId: String, val result: LinkReason, val attempts: Int) : LinkEvent
    data class Recovered(override val deviceId: String, val durationMs: Long, val attempts: Int) : LinkEvent
}

/**
 * Per-peer outage bookkeeping, fed from the existing connect/disconnect paths. An outage opens on
 * the first failure (a lost session, or a failed connect while none is open), counts failed
 * reconnects, and closes on the next authenticated session. It is persisted when it opens, on each
 * failure and when it closes - so a process killed mid-outage still leaves it OPEN, and the next
 * process marks it APP_RESTARTED. If that peer then fails again before it connects, the restored
 * outage continues (same start, reason and attempts, flagged restartedDuringOutage) instead of being
 * replaced; if it connects first, the APP_RESTARTED record stays as the evidence. Callers record
 * only trusted peers. Thread-safe.
 */
internal class LinkOutageTracker(private val store: OutageStore, private val now: () -> Long = System::currentTimeMillis) {
    data class PeerLink(
        val lastDisconnect: Pair<LinkReason, Long>? = null,
        /** null reason = the last connect succeeded. */
        val lastConnect: Pair<LinkReason?, Long>? = null,
        val open: OutageSummary? = null,
    )

    private val links = mutableMapOf<String, PeerLink>()
    private val lastOutages = mutableMapOf<String, OutageSummary>()
    /** Outages the previous process left open, until this process connects to or loses that peer. */
    private val restored = mutableMapOf<String, OutageSummary>()

    init {
        runCatching { store.all() }.getOrDefault(emptyMap()).forEach { (deviceId, value) ->
            val summary = OutageSummary.fromJson(value) ?: return@forEach
            if (summary.resolution == OutageResolution.OPEN) {
                val restarted = summary.copy(resolution = OutageResolution.APP_RESTARTED)
                restored[deviceId] = restarted
                persist(deviceId, restarted)
            } else {
                lastOutages[deviceId] = summary
            }
        }
    }

    /** A new outage, or the one the previous process left open for this peer. */
    private fun openOutage(deviceId: String, at: Long, reason: LinkReason): OutageSummary =
        restored.remove(deviceId)?.copy(resolution = OutageResolution.OPEN, restartedDuringOutage = true)
            ?: OutageSummary(at, reason, 0, null, null, OutageResolution.OPEN)

    @Synchronized
    fun disconnected(deviceId: String, reason: LinkReason): List<LinkEvent> {
        val link = links[deviceId] ?: PeerLink()
        val at = now()
        if (link.open != null) {
            links[deviceId] = link.copy(lastDisconnect = reason to at)
            return emptyList()
        }
        val open = openOutage(deviceId, at, reason)
        links[deviceId] = link.copy(lastDisconnect = reason to at, open = open)
        persist(deviceId, open)
        return listOf(LinkEvent.OutageStarted(deviceId, reason))
    }

    @Synchronized
    fun connectFailed(deviceId: String, result: LinkReason): List<LinkEvent> {
        val link = links[deviceId] ?: PeerLink()
        val at = now()
        val events = mutableListOf<LinkEvent>()
        val current = link.open ?: openOutage(deviceId, at, result).also { events += LinkEvent.OutageStarted(deviceId, it.reason) }
        val updated = current.copy(attempts = current.attempts + 1, lastResult = result)
        links[deviceId] = link.copy(lastConnect = result to at, open = updated)
        // One event for the first failure, for a different failure, and for every tenth repeat;
        // the stored summary always has the current count.
        if (updated.attempts == 1 || current.lastResult != result || updated.attempts % 10 == 0) {
            events += LinkEvent.ConnectFailed(deviceId, result, updated.attempts)
        }
        persist(deviceId, updated)
        return events
    }

    @Synchronized
    fun connected(deviceId: String): List<LinkEvent> {
        val link = links[deviceId] ?: PeerLink()
        val at = now()
        val open = link.open
        links[deviceId] = link.copy(lastConnect = null to at, open = null)
        restored.remove(deviceId) // its APP_RESTARTED record stays as the last outage
        if (open == null) return emptyList()
        val recovered = open.copy(endedAtMs = at, resolution = OutageResolution.RECOVERED)
        persist(deviceId, recovered)
        return listOf(LinkEvent.Recovered(deviceId, recovered.durationMs ?: 0, open.attempts))
    }

    /** The device was forgotten: nothing about it is kept or exported any more. */
    @Synchronized
    fun forget(deviceId: String) {
        links.remove(deviceId)
        lastOutages.remove(deviceId)
        restored.remove(deviceId)
        runCatching { store.remove(deviceId) }
    }

    @Synchronized fun links(): Map<String, PeerLink> = links.toMap()

    @Synchronized fun lastOutages(): Map<String, OutageSummary> = lastOutages.toMap()

    private fun persist(deviceId: String, summary: OutageSummary) {
        lastOutages[deviceId] = summary
        runCatching { store.save(deviceId, summary.toJson().toString()) }
    }
}

/** The app's OutageStore: one small JSON summary per peer, no addresses or content. */
internal class SharedPreferencesOutageStore(context: android.content.Context) : OutageStore {
    private val preferences = context.getSharedPreferences("telun.diagnostics", android.content.Context.MODE_PRIVATE)

    override fun all(): Map<String, String> = preferences.all.mapNotNull { (key, value) ->
        if (key.startsWith(KEY_PREFIX) && value is String) key.removePrefix(KEY_PREFIX) to value else null
    }.toMap()

    override fun save(deviceId: String, summary: String) {
        preferences.edit().putString(KEY_PREFIX + deviceId, summary).apply()
    }

    override fun remove(deviceId: String) {
        preferences.edit().remove(KEY_PREFIX + deviceId).apply()
    }

    private companion object {
        const val KEY_PREFIX = "outage."
    }
}
