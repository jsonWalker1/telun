package dev.bridgey.android

import android.os.SystemClock

/**
 * The line a running transfer shows: "42% · 3 MB / 7 MB · 1 MB/s · 5 sec left". Both directions use it.
 * The speed is smoothed (70 % history, 30 % the latest sample) and the line is rebuilt at most four times a second.
 */
internal class TransferProgress(private val totalBytes: Long, private val clock: () -> Long = SystemClock::elapsedRealtime) {
    private var lastUpdateAt = clock()
    private var lastBytes = 0L
    private var smoothedBytesPerSecond = 0.0

    /** Null while it is too soon since the last line, unless [force] or the transfer is complete. */
    fun status(transferred: Long, force: Boolean = false): String? {
        val now = clock()
        val elapsedMs = now - lastUpdateAt
        if (!force && elapsedMs < 250 && transferred < totalBytes) return null
        if (elapsedMs > 0) {
            val sample = (transferred - lastBytes).coerceAtLeast(0) * 1000.0 / elapsedMs
            smoothedBytesPerSecond = if (smoothedBytesPerSecond == 0.0) sample else smoothedBytesPerSecond * 0.7 + sample * 0.3
        }
        lastUpdateAt = now
        lastBytes = transferred
        val percent = if (totalBytes == 0L) 100 else ((transferred * 100) / totalBytes).coerceIn(0, 100)
        val remaining = (totalBytes - transferred).coerceAtLeast(0)
        val eta = if (smoothedBytesPerSecond >= 1 && remaining > 0) duration((remaining / smoothedBytesPerSecond).toLong()) else "calculating…"
        return "$percent% · ${bytes(transferred)} / ${bytes(totalBytes)} · ${bytes(smoothedBytesPerSecond.toLong())}/s · $eta left"
    }

    private fun bytes(count: Long): String {
        if (count < 1024) return "$count B"
        val units = arrayOf("KB", "MB", "GB", "TB")
        var value = count.toDouble()
        var unit = -1
        while (value >= 1024 && unit < units.lastIndex) {
            value /= 1024
            unit++
        }
        return if (value >= 10) "%.0f %s".format(java.util.Locale.US, value, units[unit])
        else "%.1f %s".format(java.util.Locale.US, value, units[unit])
    }

    private fun duration(seconds: Long): String = when {
        seconds < 1 -> "<1 sec"
        seconds < 60 -> "$seconds sec"
        seconds < 3600 -> "${seconds / 60} min ${seconds % 60} sec"
        else -> "${seconds / 3600} h ${(seconds % 3600) / 60} min"
    }
}
