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

    companion object { fun fromWire(value: String?): ConnectionMode? = entries.firstOrNull { it.wire == value } }
}

/** A device's mode and when the user set it (ms since 1970, the setter's clock): the later change wins on both devices. */
internal data class ConnectionModeState(val mode: ConnectionMode, val changedAt: Long) {
    fun payload(): ByteArray = JSONObject().put("mode", mode.wire).put("changedAt", changedAt).toString().toByteArray(Charsets.UTF_8)

    companion object {
        val INITIAL = ConnectionModeState(ConnectionMode.AUTOMATIC, 0)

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

    fun resolve(local: ConnectionModeState, remote: ConnectionModeState): Outcome = when {
        remote.changedAt > local.changedAt -> if (remote.mode == local.mode) Outcome.KEEP else Outcome.ADOPT
        remote.changedAt < local.changedAt && remote.mode != local.mode -> Outcome.REPLY
        else -> Outcome.KEEP
    }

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
    @Synchronized fun forget(deviceId: String) { if (states.remove(deviceId) != null) save() }

    private fun save() {
        val json = JSONObject()
        states.forEach { (id, s) -> json.put(id, JSONObject().put("mode", s.mode.wire).put("changedAt", s.changedAt)) }
        preferences.edit().putString(KEY, json.toString()).apply()
    }

    private companion object { const val KEY = "connection_modes" }
}
