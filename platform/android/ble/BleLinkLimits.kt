package dev.telun.android

// BLE TRANSPORT (Phase B1) - pure state of the phone's BLE side, ported from the hardware-tested POC
// (experiments/ble-transport-poc, Phase A1 + test 6): connection admission, the authenticated link of
// each trusted device, the bounded notification queue and the adapter on/off reaction. No Android
// APIs (JVM unit tests); BlePeripheral owns the timers and the Bluetooth calls.

/**
 * Admits at most [maxConnections] BLE connections and gives each one [authTimeoutMs] to
 * authenticate. Every connection gets a token (a generation number): a timer, an authentication or
 * a disconnect carrying an older token is stale and never touches a newer connection that reuses
 * the same key. At the limit a newcomer evicts the oldest AUTHENTICATING connection that is at least
 * [minEvictAgeMs] old (SV2-F8: strangers cannot hold every slot); with none, the newcomer is refused.
 * An authenticated connection is never evicted.
 *
 * Why 10 s: measured, a BLE connection authenticates ~1 s after the GATT connect (subscribe ~0.7 s
 * + handshake ~150 ms); an unauthenticated client holds a slot for at most 10 s (test 7: 10.8 s).
 * Why 4: test 6 measured two Macs on one phone without interference; 4 leaves room for every
 * trusted Mac of a household while an unauthenticated client can only take a bounded share.
 */
internal class BleAdmission(
    val maxConnections: Int = 4,
    val authTimeoutMs: Long = 10_000,
    val minEvictAgeMs: Long = 3_000
) {
    enum class State { AUTHENTICATING, AUTHENTICATED }

    data class Admitted(val key: String, val token: Long, val evicted: Admitted? = null)

    private data class Entry(val token: Long, var state: State, val timestamp: Long)

    private val entries = LinkedHashMap<String, Entry>()
    private var nextToken = 1L

    /**
     * A new connection: admitted with a fresh token, or null when the limit is reached and nothing can
     * be evicted (refuse it). [Admitted.evicted] names the connection that made room; the caller closes it.
     */
    @Synchronized fun onConnected(key: String, nowMs: Long): Admitted? {
        entries.remove(key) // the same key reconnecting: the old entry is gone (its callbacks become stale)

        var evicted: Admitted? = null
        if (entries.size >= maxConnections) {
            val iterator = entries.entries.iterator()
            while (iterator.hasNext()) {
                val entryMap = iterator.next()
                val entryKey = entryMap.key
                val entry = entryMap.value

                if (entry.state == State.AUTHENTICATING && (nowMs - entry.timestamp) >= minEvictAgeMs) {
                    evicted = Admitted(entryKey, entry.token)
                    iterator.remove()
                    break
                }
            }
            if (evicted == null) return null
        }

        val token = nextToken++
        entries[key] = Entry(token, State.AUTHENTICATING, nowMs)
        return Admitted(key, token, evicted)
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

    /** True while this exact connection still holds its slot (not expired, replaced or gone). */
    @Synchronized fun isActive(key: String, token: Long): Boolean = entries[key]?.token == token

    @Synchronized fun clear() = entries.clear()

    @Synchronized fun size(): Int = entries.size
}

/**
 * The authenticated link of each trusted device: at most one per deviceId (the invariant the
 * production session manager keeps for sessions, kept separately for this transport). A newer
 * authenticated connection of the same device replaces the older one - after a Mac sleep the
 * phone may still hold the old, dead connection while the Mac reconnects (measured).
 */
internal class BleLinkTable<Link : Any> {
    private val byDevice = LinkedHashMap<String, Link>()

    /** Records [link] for [deviceId]; returns the link it replaced (the caller closes it). */
    @Synchronized fun put(deviceId: String, link: Link): Link? = byDevice.put(deviceId, link)?.takeIf { it !== link }

    /** Removes [link] only if it is still the device's current link (a stale close never removes a newer one). */
    @Synchronized fun remove(deviceId: String, link: Link): Boolean {
        if (byDevice[deviceId] !== link) return false
        byDevice.remove(deviceId)
        return true
    }

    @Synchronized fun get(deviceId: String): Link? = byDevice[deviceId]

    @Synchronized fun take(deviceId: String): Link? = byDevice.remove(deviceId)

    @Synchronized fun takeAll(): List<Link> = byDevice.values.toList().also { byDevice.clear() }

    @Synchronized fun deviceIds(): Set<String> = byDevice.keys.toSet()

    @Synchronized fun snapshot(): Map<String, Link> = byDevice.toMap()
}

/**
 * The chunks still to be notified on one BLE connection. A frame is queued whole or not at all: a
 * partial frame would corrupt the byte stream, so a full queue refuses the frame and the caller
 * reports the failure (nothing is dropped while reported as sent).
 */
internal class BleNotifyQueue(val maxChunks: Int = 128) {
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
 * What the BLE side does when the Bluetooth adapter changes state. A GATT server and an
 * advertisement do not survive Bluetooth off/on (measured: the Mac never found the phone again).
 * This is the adapter lifecycle only - never a general recovery strategy: off tears down once, on
 * starts once, repeated or intermediate states do nothing.
 */
internal class BleRadio {
    enum class Action { NONE, TEARDOWN, RESTART }

    var bleStarted = false
        private set

    @Synchronized fun started() { bleStarted = true }

    @Synchronized fun stopped() { bleStarted = false }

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

/** The runtime permissions the BLE peripheral needs on Android 12+ ("Nearby devices"). */
internal val BLE_RUNTIME_PERMISSIONS = listOf("android.permission.BLUETOOTH_ADVERTISE", "android.permission.BLUETOOTH_CONNECT")

/** Whether the BLE peripheral cannot start for lack of a runtime permission ([granted] = checkSelfPermission). */
internal fun blePermissionsMissing(sdkInt: Int, granted: (String) -> Boolean): Boolean =
    sdkInt >= 31 && BLE_RUNTIME_PERMISSIONS.any { !granted(it) }

/**
 * D2 (HW 2026-11-17): reports the moment the "Nearby devices" permission goes from missing to granted,
 * once, so BLE starts right away (no app restart); repeated checks with it granted report nothing.
 */
internal class BlePermissionWatch(missing: Boolean) {
    private var missing = missing

    @Synchronized
    fun update(nowMissing: Boolean): Boolean {
        val granted = missing && !nowMissing
        missing = nowMissing
        return granted
    }
}

/**
 * BLE notify-path observability (diagnostics only), for correlation with the Mac's write path: one
 * connection's outgoing notifications. Android reports each notification with onNotificationSent
 * (status), but sometimes not at all (measured on the S23) - then the 500 ms watchdog frees the
 * slot; those are counted. Nothing here changes what is sent or when. Times are elapsedRealtime.
 */
internal class BleNotifyStats {
    var queueDepth = 0; private set
    var maxQueueDepth = 0; private set
    /** notifyCharacteristicChanged accepted by the stack / refused (busy - retried in 5 ms). */
    var started = 0; private set
    var busy = 0; private set
    /** onNotificationSent callbacks, those with a non-success status, and watchdog releases. */
    var sentCallbacks = 0; private set
    var failedCallbacks = 0; private set
    var watchdogReleases = 0; private set
    var lastStartedMs: Long? = null; private set
    var lastSentCallbackMs: Long? = null; private set

    @Synchronized fun queued(depth: Int) { queueDepth = depth; maxQueueDepth = maxOf(maxQueueDepth, depth) }
    @Synchronized fun started(depth: Int, nowMs: Long) { started++; queueDepth = depth; lastStartedMs = nowMs }
    @Synchronized fun busy() { busy++ }
    @Synchronized fun sent(success: Boolean, nowMs: Long) { sentCallbacks++; if (!success) failedCallbacks++; lastSentCallbackMs = nowMs }
    @Synchronized fun watchdogReleased() { watchdogReleases++ }

    @Synchronized fun snapshot(nowMs: Long, lastReceivedMs: Long, refusedFrames: Int): Map<String, Any?> = mapOf(
        "queue" to queueDepth, "maxQueue" to maxQueueDepth, "started" to started, "busy" to busy,
        "sentCallbacks" to sentCallbacks, "failedCallbacks" to failedCallbacks, "watchdogReleases" to watchdogReleases,
        "sinceStartedMs" to lastStartedMs?.let { nowMs - it }, "sinceSentCallbackMs" to lastSentCallbackMs?.let { nowMs - it },
        "sinceReceivedMs" to nowMs - lastReceivedMs, "refused" to refusedFrames,
    )
}

/**
 * Centrals this phone closed or refused, whose physical link may linger (measured, test 7): no new
 * slot and no new handshake while ignored. An entry ends with the stack's disconnect or new
 * connection report - or after [ttlMs]: Samsung stops reporting a central's connection state to a
 * GATT server that cancelled it, so without the expiry one failed handshake would refuse that Mac
 * until the app restarts (HW 2026-11-15). Expired, the central is admitted like any newcomer and
 * still has to authenticate within the auth timeout.
 */
internal class BleIgnoredCentrals(val ttlMs: Long = 30_000) {
    private val since = HashMap<String, Long>()

    fun add(key: String, nowMs: Long) {
        since[key] = nowMs
    }

    fun remove(key: String) {
        since.remove(key)
    }

    /** True while [key] is ignored; an expired entry is dropped. */
    fun contains(key: String, nowMs: Long): Boolean {
        val at = since[key] ?: return false
        if (nowMs - at < ttlMs) return true
        since.remove(key)
        return false
    }

    fun clear() = since.clear()
}

/** Audit C-14: the wait before advertising is started again after failure number [failures] (0-based): 2, 4, 8, 16, 32 s, then 60 s. */
internal fun bleAdvertiseRetryDelayMs(failures: Int): Long = minOf(2_000L shl failures.coerceIn(0, 5), 60_000L)

/** Audit C-25: the wait before a busy notification is tried again, after busy answer number [busyRetries] (0-based): 5, 10 … 200 ms. */
internal fun bleBusyRetryDelayMs(busyRetries: Int): Long = minOf(5L shl busyRetries.coerceIn(0, 6), 200L)
