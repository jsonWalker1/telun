package dev.telun.android

import java.util.concurrent.ConcurrentHashMap

/**
 * PROD-63: the Macs that said they are going to sleep (`link.mode` status "sleep"). Such a Mac is not dialled, not
 * waited for and not retried until it speaks again (a session or its Bluetooth link): a sleeping Mac stays visible
 * in mDNS (Bonjour Sleep Proxy), and every dial woke it for a few seconds (night 27.-28. 12.: 69 Wi-Fi/Bluetooth
 * dark wakes, a heartbeat timeout every 2 min 20 s). Per Mac: the others are not touched; when every Mac sleeps the
 * phone is quiet. A Mac that never speaks again counts as awake after [maxAsleepMillis], so a lost wake-up never
 * leaves it unreachable for good. In memory: a restart of the phone forgets it (and dials once, as before).
 */
internal class PeerSleep(private val maxAsleepMillis: Long = MAX_ASLEEP_MILLIS) {
    private val since = ConcurrentHashMap<String, Long>()

    /** [deviceId] said it goes to sleep at [now] (elapsed realtime). */
    fun asleep(deviceId: String, now: Long) {
        since[deviceId] = now
    }

    /** [deviceId] spoke again. True when it was asleep. */
    fun woke(deviceId: String): Boolean = since.remove(deviceId) != null

    fun isAsleep(deviceId: String, now: Long): Boolean {
        val at = since[deviceId] ?: return false
        if (now - at <= maxAsleepMillis) return true
        since.remove(deviceId, at)
        return false
    }

    /** Forget, QR replacement: nothing of the device stays. */
    fun forget(deviceId: String) {
        since.remove(deviceId)
    }

    companion object {
        const val STATUS = "sleep"
        const val MAX_ASLEEP_MILLIS = 16 * 60 * 60 * 1000L
    }
}
