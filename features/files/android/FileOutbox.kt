package dev.bridgey.android

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import java.io.File
import java.util.UUID

/**
 * Files shared to a Mac that isn't connected (ux 2026-11-21): copied into the app's own storage
 * (a share's read grant does not outlive the share), then sent when that Mac's session comes back.
 * Layout: `outbox/<device id hex>/<uuid>/<name>`, written under `outbox/.staging` first and moved in
 * whole, so a pass never sees a half-copied file. Never sent to another Mac. Kept 24 h at most.
 */
internal class FileOutbox(
    private val root: File,
    private val resolver: android.content.ContentResolver? = null,
    private val maxBytes: Long = MAX_BYTES,
    private val maxTotalBytes: Long = MAX_TOTAL_BYTES,
    private val minFreeBytes: Long = MIN_FREE_BYTES,
) {
    constructor(context: Context) : this(File(context.filesDir, "outbox"), context.contentResolver)

    private val staging = File(root, ".staging")

    enum class Result { QUEUED, TOO_LARGE, FULL, NO_SPACE, UNREADABLE }

    /** Copies [uri] for [deviceId]. */
    fun enqueue(deviceId: String, uri: Uri): Result {
        val (name, declared) = metadata(uri)
        return enqueue(deviceId, name, declared) { resolver?.openInputStream(uri) }
    }

    /** One copy at a time, so the limits hold under concurrent shares. [declared] -1: size unknown. */
    @Synchronized
    fun enqueue(deviceId: String, name: String, declared: Long, open: () -> java.io.InputStream?): Result {
        prune()
        if (count(deviceId) >= MAX_FILES) return Result.FULL
        if (declared > maxBytes) return Result.TOO_LARGE
        val room = maxTotalBytes - totalBytes()
        if (declared > room) return Result.FULL
        if (declared >= 0 && root.apply { mkdirs() }.usableSpace - declared < minFreeBytes) return Result.NO_SPACE
        val id = UUID.randomUUID().toString()
        val dir = File(staging, id)
        if (!dir.mkdirs()) return Result.NO_SPACE
        val target = File(dir, safeName(name))
        // The provider's size may be missing or wrong: the copy itself stops at the limit.
        val limit = minOf(maxBytes, room)
        val outcome = runCatching {
            val input = open() ?: return@runCatching Result.UNREADABLE
            input.use { source ->
                target.outputStream().use { sink ->
                    val buffer = ByteArray(64 * 1024)
                    var written = 0L
                    while (true) {
                        val read = source.read(buffer)
                        if (read < 0) break
                        written += read
                        if (written > limit) return@runCatching if (written > maxBytes) Result.TOO_LARGE else Result.FULL
                        sink.write(buffer, 0, read)
                    }
                }
            }
            Result.QUEUED
        }.getOrElse { if (root.usableSpace < minFreeBytes) Result.NO_SPACE else Result.UNREADABLE }
        if (outcome != Result.QUEUED) {
            dir.deleteRecursively()
            return outcome
        }
        val deviceDir = File(root, hex(deviceId)).apply { mkdirs() }
        if (!dir.renameTo(File(deviceDir, id))) {
            dir.deleteRecursively()
            return Result.NO_SPACE
        }
        return Result.QUEUED
    }

    /** The files waiting for [deviceId], oldest first; the caller sends and then [done]s each. */
    fun take(deviceId: String): List<File> =
        File(root, hex(deviceId)).listFiles().orEmpty()
            .sortedBy { it.lastModified() }
            .mapNotNull { it.listFiles()?.firstOrNull() }

    fun count(deviceId: String): Int = File(root, hex(deviceId)).listFiles()?.size ?: 0

    fun counts(): Map<String, Int> =
        root.listFiles().orEmpty().filter { it != staging }
            .mapNotNull { dir -> unhex(dir.name)?.let { it to (dir.listFiles()?.size ?: 0) } }
            .filter { it.second > 0 }.toMap()

    fun done(file: File) {
        file.parentFile?.deleteRecursively()
    }

    /** Synchronized with [enqueue], so a copy still running during Forget cannot land after it (review Q1). */
    @Synchronized fun clear(deviceId: String) {
        File(root, hex(deviceId)).deleteRecursively()
    }

    /** Drops what has waited longer than a day, and staging left by a copy that never finished. */
    fun prune(nowMillis: Long = System.currentTimeMillis()) {
        root.listFiles().orEmpty().forEach { device ->
            device.listFiles().orEmpty().filter { nowMillis - it.lastModified() > MAX_AGE_MS }.forEach { it.deleteRecursively() }
        }
    }

    private fun totalBytes(): Long = root.walkTopDown().filter { it.isFile }.sumOf { it.length() }

    /** The file's name (a name only) and the size its provider reports (-1: none). */
    private fun metadata(uri: Uri): Pair<String, Long> {
        var name: String? = null
        var size = -1L
        runCatching {
            resolver!!.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { c ->
                if (c.moveToFirst()) {
                    name = c.getString(0)
                    if (!c.isNull(1)) size = c.getLong(1)
                }
            }
        }
        return (name ?: uri.lastPathSegment).orEmpty() to size
    }

    companion object {
        const val MAX_FILES = 50
        const val MAX_BYTES = 2L * 1024 * 1024 * 1024
        const val MAX_TOTAL_BYTES = 4L * 1024 * 1024 * 1024
        const val MIN_FREE_BYTES = 500L * 1024 * 1024
        const val MAX_AGE_MS = 24L * 60 * 60 * 1000

        /** A file name only: no path, no leading dots, at most 255 characters. */
        fun safeName(name: String?): String =
            name.orEmpty().substringAfterLast('/').trimStart('.').replace(Regex("[\\u0000-\\u001f]"), "")
                .take(255).ifBlank { "file" }

        fun hex(value: String): String = value.toByteArray().joinToString("") { "%02x".format(it) }

        fun unhex(value: String): String? = runCatching {
            if (value.length % 2 != 0) return null
            String(value.chunked(2).map { it.toInt(16).toByte() }.toByteArray())
        }.getOrNull()
    }
}
