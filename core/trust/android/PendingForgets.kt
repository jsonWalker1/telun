package dev.bridgey.android

import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * TLS-30: a Forget that first tells the Mac over its live session (`trust.forgotten`) and runs when the Mac closed the session, or [timeoutMillis]
 * after the tap at the latest. Moved out of PairingCoordinator so that it can be tested without one.
 *  - The notice is written on its own: a blocked write (a full send buffer, a Mac that stopped reading) is not ended by an interrupt, so nothing
 *    waits for it. The Forget ends the session, and that ends the write.
 *  - The Forget runs also when [scope] is cancelled first (the service stops).
 *  - One per Mac: a second tap while it waits does nothing.
 *  - It runs only while the Mac's trust generation is the one at the tap: a new pairing in between is not removed by an old Forget.
 */
internal class PendingForgets(
    private val scope: CoroutineScope,
    private val generation: (String) -> Long,
    private val forget: (String) -> Unit,
    private val record: (deviceId: String, outcome: String) -> Unit,
    private val timeoutMillis: Long = TIMEOUT_MILLIS,
    private val io: CoroutineDispatcher = Dispatchers.IO,
) {
    companion object {
        /** How long a Forget waits for the Mac to close the session after its notice. */
        const val TIMEOUT_MILLIS = 2_000L
        private const val POLL_MILLIS = 50L
    }

    private val pending = ConcurrentHashMap<String, Long>()

    /** False when a Forget of [deviceId] is already waiting. [sendNotice] runs on [io]; [isOpen] says whether the session is still there. */
    fun start(deviceId: String, sendNotice: () -> Boolean, isOpen: () -> Boolean): Boolean {
        if (pending.putIfAbsent(deviceId, generation(deviceId)) != null) return false
        scope.launch(io) { if (!sendNotice()) record(deviceId, "not_sent") }
        // ATOMIC: a scope cancelled before this coroutine started still runs it up to its first suspension, so `finally` runs too.
        scope.launch(start = CoroutineStart.ATOMIC) {
            var outcome = "stopped"
            try {
                outcome = withTimeoutOrNull(timeoutMillis) {
                    while (isOpen()) delay(POLL_MILLIS)
                    "closed_there"
                } ?: "timed_out"
            } finally {
                finish(deviceId, outcome)
            }
        }
        return true
    }

    private fun finish(deviceId: String, outcome: String) {
        val atTap = pending.remove(deviceId) ?: return
        if (generation(deviceId) != atTap) return record(deviceId, "superseded")
        record(deviceId, outcome)
        forget(deviceId)
    }
}
