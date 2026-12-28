package dev.telun.android

import android.content.SharedPreferences
import org.json.JSONObject

/**
 * PROD-57: how this phone is connected to one paired Mac, chosen by the user on either device and kept on both (the twin of
 * ConnectionMode.swift). Automatic: Wi-Fi (TCP) and Bluetooth. Bluetooth only: no Wi-Fi dialling. Disconnected: nothing is
 * shared; the Bluetooth link stays open only as a muted control channel (link.mode, net.hotspot), so Connect works on either
 * device even without a shared network.
 */
internal enum class ConnectionMode(val wire: String) {
    AUTOMATIC("automatic"), BLUETOOTH_ONLY("bluetooth_only"), DISCONNECTED("disconnected");

    val usesWiFi: Boolean get() = this == AUTOMATIC
    val linkMuted: Boolean get() = this == DISCONNECTED
    /** Review D1: on a tie the more private mode wins on both devices. */
    val privacyRank: Int get() = ordinal

    companion object { fun fromWire(value: String?): ConnectionMode? = entries.firstOrNull { it.wire == value } }
}

/** A device's mode and when the user set it (ms since 1970, the setter's clock): the later change wins on both devices. */
internal data class ConnectionModeState(val mode: ConnectionMode, val changedAt: Long) {
    fun payload(): ByteArray = JSONObject().put("mode", mode.wire).put("changedAt", changedAt).toString().toByteArray(Charsets.UTF_8)

    companion object {
        val INITIAL = ConnectionModeState(ConnectionMode.AUTOMATIC, 0)

        /** TLN-0037 (review D5): `{"status":"off"}` over the Bluetooth link = Telun is turning off on this phone. */
        fun turnedOffPayload(): ByteArray = JSONObject().put("status", "off").toString().toByteArray(Charsets.UTF_8)

        /** PROD-63: `{"status":"sleep"}` over the Bluetooth link = the Mac goes to sleep. */
        fun isSleep(bytes: ByteArray): Boolean = runCatching {
            bytes.size <= 256 && JSONObject(bytes.toString(Charsets.UTF_8)).optString("status") == PeerSleep.STATUS
        }.getOrDefault(false)

        /** The `link.mode` payload; null when not valid. */
        fun parse(bytes: ByteArray): ConnectionModeState? = runCatching {
            if (bytes.size > 256) return null
            val json = JSONObject(bytes.toString(Charsets.UTF_8))
            val mode = ConnectionMode.fromWire(json.getString("mode")) ?: return null
            val at = json.getLong("changedAt").takeIf { it >= 0 } ?: return null
            ConnectionModeState(mode, at)
        }.getOrNull()
    }
}

internal object ConnectionModeSync {
    /** The kinds a muted (Disconnected) Bluetooth link still carries. */
    val LINK_CONTROL_KINDS = setOf("link.mode", "net.hotspot")

    enum class Outcome { ADOPT, REPLY, KEEP }

    /** How far ahead of this device's clock a peer's change may be (review L-1/F1: a far-future stamp would pin a mode). */
    const val MAX_CLOCK_SKEW_MS = 5 * 60 * 1000L

    fun resolve(local: ConnectionModeState, remote: ConnectionModeState): Outcome = when {
        remote.mode == local.mode -> Outcome.KEEP
        remote.changedAt != local.changedAt -> if (remote.changedAt > local.changedAt) Outcome.ADOPT else Outcome.REPLY
        remote.mode.privacyRank > local.mode.privacyRank -> Outcome.ADOPT // review D1: a tie converges
        else -> Outcome.REPLY
    }

    /** The stamp of the user's own change: never older than what this device holds, so the user's change always wins (review F1). */
    fun stamp(local: ConnectionModeState, now: Long): Long = maxOf(now, if (local.changedAt < Long.MAX_VALUE) local.changedAt + 1 else Long.MAX_VALUE)

    /** A peer's change with its stamp at most [MAX_CLOCK_SKEW_MS] ahead of this device's clock (review L-1). */
    fun bounded(remote: ConnectionModeState, now: Long): ConnectionModeState =
        remote.copy(changedAt = minOf(remote.changedAt, if (now > Long.MAX_VALUE - MAX_CLOCK_SKEW_MS) Long.MAX_VALUE else now + MAX_CLOCK_SKEW_MS))

    fun linkAllows(kind: String, mode: ConnectionMode): Boolean = !mode.linkMuted || kind in LINK_CONTROL_KINDS
}

/** The modes of all paired Macs, kept across restarts (SharedPreferences, one JSON object). Thread-safe. */
internal class ConnectionModeStore(private val preferences: SharedPreferences) {
    private val states = java.util.concurrent.ConcurrentHashMap<String, ConnectionModeState>()

    init {
        runCatching {
            val json = JSONObject(preferences.getString(KEY, "{}") ?: "{}")
            json.keys().forEach { id ->
                val entry = json.getJSONObject(id)
                ConnectionMode.fromWire(entry.optString("mode"))?.let { states[id] = ConnectionModeState(it, entry.optLong("changedAt")) }
            }
        }
    }

    fun state(deviceId: String): ConnectionModeState = states[deviceId] ?: ConnectionModeState.INITIAL
    fun mode(deviceId: String): ConnectionMode = state(deviceId).mode
    fun all(): Map<String, ConnectionModeState> = HashMap(states)

    @Synchronized fun set(deviceId: String, state: ConnectionModeState) { states[deviceId] = state; save() }

    /** Review F3: the user's change, stamped against the state it replaces, in one step. */
    @Synchronized fun setByUser(deviceId: String, mode: ConnectionMode, now: Long): ConnectionModeState =
        ConnectionModeState(mode, ConnectionModeSync.stamp(state(deviceId), now)).also { set(deviceId, it) }

    /** Review F3: a peer's change resolved and, when newer, stored in one step; returns the outcome and the local state it was resolved against. */
    @Synchronized fun resolveRemote(deviceId: String, remote: ConnectionModeState): Pair<ConnectionModeSync.Outcome, ConnectionModeState> {
        val local = state(deviceId)
        val outcome = ConnectionModeSync.resolve(local, remote)
        if (outcome == ConnectionModeSync.Outcome.ADOPT) set(deviceId, remote)
        return outcome to local
    }
    @Synchronized fun forget(deviceId: String) { if (states.remove(deviceId) != null) save() }

    private fun save() {
        val json = JSONObject()
        states.forEach { (id, s) -> json.put(id, JSONObject().put("mode", s.mode.wire).put("changedAt", s.changedAt)) }
        preferences.edit().putString(KEY, json.toString()).apply()
    }

    private companion object { const val KEY = "connection_modes" }
}
