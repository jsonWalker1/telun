package dev.telun.android

import android.content.Context
import android.content.pm.ApplicationInfo
import android.os.Build
import android.os.Process
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * DEBUG BUILDS ONLY (TLN-0013/0014, owner 2026-11-27): keeps this app's own log (pairing, connection,
 * Bluetooth calls made from this process) in a file that survives app and phone restarts, so a phone
 * that can't be wired to adb can still send it (Settings ▸ Privacy ▸ Share debug log). An app reads
 * only its own process's log; nothing is sent anywhere unless the user shares the file.
 * Never runs in a release build.
 */
internal object DebugLogRecorder {
    private const val DIRECTORY = "debuglog"
    private const val CURRENT = "telun-debug.log"
    private const val PREVIOUS = "telun-debug.1.log"
    private const val MAX_BYTES = 4L * 1024 * 1024

    fun isDebugBuild(context: Context): Boolean =
        (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0

    fun start(context: Context) {
        if (!isDebugBuild(context)) return
        val directory = File(context.filesDir, DIRECTORY).apply { mkdirs() }
        Thread({ record(context, directory) }, "telun-debug-log").apply { isDaemon = true }.start()
    }

    private fun record(context: Context, directory: File) {
        runCatching {
            var file = rotateIfNeeded(directory)
            file.appendText(header(context))
            val process = ProcessBuilder("/system/bin/logcat", "-v", "threadtime", "--pid=${Process.myPid()}")
                .redirectErrorStream(true).start()
            process.inputStream.bufferedReader().useLines { lines ->
                var written = file.length()
                var writer = java.io.BufferedWriter(java.io.FileWriter(file, true))
                try {
                    for (line in lines) {
                        writer.appendLine(line)
                        written += line.length + 1
                        writer.flush() // a reboot or a kill must not lose the last lines
                        if (written > MAX_BYTES) {
                            writer.close()
                            file = rotateIfNeeded(directory)
                            writer = java.io.BufferedWriter(java.io.FileWriter(file, true))
                            written = file.length()
                        }
                    }
                } finally {
                    writer.close()
                }
            }
        }
    }

    private fun rotateIfNeeded(directory: File): File {
        val current = File(directory, CURRENT)
        if (current.length() > MAX_BYTES) {
            val previous = File(directory, PREVIOUS)
            previous.delete()
            current.renameTo(previous)
        }
        return File(directory, CURRENT)
    }

    private fun header(context: Context): String {
        val version = runCatching { context.packageManager.getPackageInfo(context.packageName, 0).versionName }.getOrNull() ?: "?"
        val time = SimpleDateFormat("yyyy-MM-dd HH:mm:ss Z", Locale.US).format(Date())
        return "\n===== Telun debug log · app start $time · ${Build.MANUFACTURER} ${Build.MODEL} · Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT}) · Telun $version · pid ${Process.myPid()} =====\n"
    }

    /** Both files (older first) in one shareable text file under cache/diagnostics/. */
    fun exportFile(context: Context): File? = runCatching {
        val directory = File(context.filesDir, DIRECTORY)
        val parts = listOf(File(directory, PREVIOUS), File(directory, CURRENT)).filter { it.exists() }
        if (parts.isEmpty()) return null
        val out = File(File(context.cacheDir, "diagnostics").apply { mkdirs() }, "Telun-debug-log.txt")
        out.bufferedWriter(Charsets.UTF_8).use { writer ->
            writer.appendLine("Telun debug log (debug build). It may contain device names and network addresses; share it only with the developer.")
            parts.forEach { part -> part.bufferedReader(Charsets.UTF_8).use { it.copyTo(writer) } }
        }
        out
    }.getOrNull()
}
