package dev.bridgey.android

/**
 * How many dropped messages one session may produce before it is ended. A message that fails its checks is dropped and
 * the session stays (docs/protocol.md, "A message that fails its checks"); a peer that keeps sending such messages is
 * broken or hostile, so a burst inside [WINDOW_MS] ends the session after all. The same limits as the Mac's
 * InvalidMessageBudget.
 */
internal class InvalidMessageBudget {
    private val times = ArrayDeque<Long>()

    /** Counts one dropped message at [nowMs] (monotonic); true when the budget is spent and the session should end. */
    @Synchronized
    fun spend(nowMs: Long = android.os.SystemClock.elapsedRealtime()): Boolean {
        times.addLast(nowMs)
        while (times.isNotEmpty() && nowMs - times.first() > WINDOW_MS) times.removeFirst()
        return times.size > LIMIT
    }

    companion object {
        const val LIMIT = 16
        const val WINDOW_MS = 60_000L
    }
}
