package dev.bridgey.android

// BLE TRANSPORT POC (DEBUG builds only) - Phase A1 hardening: admission of transport connections
// and a bounded outgoing notification queue. Pure state (no Android APIs) so it is unit-tested; the
// controller owns the timers and the Bluetooth calls.

/**
 * Admits at most [maxConnections] connections per transport and gives each one [authTimeoutMs] to
 * authenticate. Every admitted connection gets a token (a generation number): a timer, an
 * authentication or a disconnect that carries an older token is stale and never touches a newer
 * connection that reuses the same key (e.g. the same Mac reconnecting from the same address).
 *
 * Why 10 s: measured on hardware, a BLE connection authenticates ~1 s after the GATT connect
 * (subscribe ~0.7 s + handshake ~150 ms) and TCP in 4-110 ms. 10 s is about 10x the slowest measured
 * case, so only a peer that does not authenticate at all is cut, and an unauthenticated client holds
 * one of the few slots for at most 10 s.
 */
internal class PocAdmission(val maxConnections: Int = 2, val authTimeoutMs: Long = 10_000) {
    enum class State { AUTHENTICATING, AUTHENTICATED }

    data class Admitted(val key: String, val token: Long)

    private data class Entry(val token: Long, var state: State)

    private val entries = LinkedHashMap<String, Entry>()
    private var nextToken = 1L

    /** A new connection: admitted with a fresh token, or null when the limit is reached (reject it). */
    @Synchronized fun onConnected(key: String): Admitted? {
        entries.remove(key) // the same key reconnecting: the old entry is gone (its callbacks become stale)
        if (entries.size >= maxConnections) return null
        val token = nextToken++
        entries[key] = Entry(token, State.AUTHENTICATING)
        return Admitted(key, token)
    }

    /** True when this exact connection may become authenticated; false for an expired or replaced one. */
    @Synchronized fun onAuthenticated(key: String, token: Long): Boolean {
        val entry = entries[key] ?: return false
        if (entry.token != token) return false
        entry.state = State.AUTHENTICATED
        return true
    }

    /** True when the timer belongs to a connection that is still unauthenticated: close it. */
    @Synchronized fun onAuthTimeout(key: String, token: Long): Boolean {
        val entry = entries[key] ?: return false
        if (entry.token != token || entry.state != State.AUTHENTICATING) return false
        entries.remove(key)
        return true
    }

    /** Removes the connection only if the token matches (a stale disconnect never removes a newer one). */
    @Synchronized fun onDisconnected(key: String, token: Long): Boolean {
        val entry = entries[key] ?: return false
        if (entry.token != token) return false
        entries.remove(key)
        return true
    }

    /** True while this exact connection still holds its application slot (not expired, replaced or gone). */
    @Synchronized fun isActive(key: String, token: Long): Boolean = entries[key]?.token == token

    @Synchronized fun isAuthenticated(key: String, token: Long): Boolean =
        entries[key]?.let { it.token == token && it.state == State.AUTHENTICATED } == true

    @Synchronized fun size(): Int = entries.size
}

/**
 * The chunks still to be notified on one BLE connection. A frame is queued whole or not at all:
 * a partial frame would corrupt the byte stream, so a full queue refuses the frame and the caller
 * reports the failure (nothing is dropped while reported as sent).
 */
internal class PocNotifyQueue(val maxChunks: Int = 256) {
    private val chunks = ArrayDeque<ByteArray>()
    var refusedFrames = 0
        private set

    @Synchronized fun offerFrame(frame: ByteArray, chunkSize: Int): Boolean {
        val size = chunkSize.coerceIn(20, 512)
        val needed = (frame.size + size - 1) / size
        if (chunks.size + needed > maxChunks) {
            refusedFrames++
            return false
        }
        var offset = 0
        while (offset < frame.size) {
            chunks.addLast(frame.copyOfRange(offset, minOf(frame.size, offset + size)))
            offset += size
        }
        return true
    }

    @Synchronized fun poll(): ByteArray? = chunks.removeFirstOrNull()

    /** A chunk the stack did not accept goes back to the front, keeping the stream order. */
    @Synchronized fun putBack(chunk: ByteArray) = chunks.addFirst(chunk)

    @Synchronized fun size(): Int = chunks.size

    @Synchronized fun clear() = chunks.clear()
}

/**
 * Phase A1: what the BLE side must do when the Bluetooth adapter changes state. A GATT server and an
 * advertisement do not survive Bluetooth off/on (measured: after the phone's Bluetooth came back the
 * Mac never found the phone again until the POC was restarted). Off tears the BLE side down once;
 * on starts it again once; repeated or intermediate states do nothing.
 */
internal class PocRadio {
    enum class Action { NONE, TEARDOWN, RESTART }

    /** True while the GATT server and advertising are (believed to be) running. */
    var bleStarted = false
        private set

    @Synchronized fun started() { bleStarted = true }

    @Synchronized fun onAdapterState(state: Int): Action = when (state) {
        STATE_TURNING_OFF, STATE_OFF -> if (bleStarted) { bleStarted = false; Action.TEARDOWN } else Action.NONE
        STATE_ON -> if (!bleStarted) Action.RESTART else Action.NONE
        else -> Action.NONE // STATE_TURNING_ON: wait for STATE_ON
    }

    companion object {
        // android.bluetooth.BluetoothAdapter constants (kept here so the logic stays a JVM unit test).
        const val STATE_OFF = 10
        const val STATE_TURNING_ON = 11
        const val STATE_ON = 12
        const val STATE_TURNING_OFF = 13
    }
}

