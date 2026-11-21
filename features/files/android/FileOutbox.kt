package dev.bridgey.android

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import java.io.File
import java.util.UUID

/**
 * Files shared to a Mac that isn't connected (ux 2026-11-21): copied into the app's own storage
 * (a share's read grant does not outlive the share), then sent when that Mac's session comes back.
 * Layout: `outbox/<device id hex>/<uuid>/<name>`. Never sent to another Mac. Kept 24 h at most.
 */
internal class FileOutbox(context: Context) {
    private val root = File(context.filesDir, "outbox")
    private val resolver = context.contentResolver

    /** Copies [uri] for [deviceId]; false when it can't be read or the outbox is full. */
    fun enqueue(deviceId: String, uri: Uri): Boolean {
        if (count(deviceId) >= MAX_FILES) return false
        val name = displayName(uri)
        val dir = File(File(root, hex(deviceId)), UUID.randomUUID().toString())
        if (!dir.mkdirs()) return false
        val target = File(dir, name)
        val copied = runCatching {
            resolver.openInputStream(uri)?.use { input -> target.outputStream().use { input.copyTo(it) } } != null
        }.getOrDefault(false)
        if (!copied || target.length() > MAX_BYTES) dir.deleteRecursively()
        return copied && target.exists()
    }

    /** The files waiting for [deviceId], oldest first; the caller sends and then [done]s each. */
    fun take(deviceId: String): List<File> =
        File(root, hex(deviceId)).listFiles().orEmpty()
            .sortedBy { it.lastModified() }
            .mapNotNull { it.listFiles()?.firstOrNull() }

    fun count(deviceId: String): Int = File(root, hex(deviceId)).listFiles()?.size ?: 0

    fun counts(): Map<String, Int> =
        root.listFiles().orEmpty().mapNotNull { dir -> unhex(dir.name)?.let { it to (dir.listFiles()?.size ?: 0) } }
            .filter { it.second > 0 }.toMap()

    fun done(file: File) {
        file.parentFile?.deleteRecursively()
    }

    fun clear(deviceId: String) {
        File(root, hex(deviceId)).deleteRecursively()
    }

    /** Drops what has waited longer than a day. */
    fun prune(nowMillis: Long = System.currentTimeMillis()) {
        root.listFiles().orEmpty().forEach { device ->
            device.listFiles().orEmpty().filter { nowMillis - it.lastModified() > MAX_AGE_MS }.forEach { it.deleteRecursively() }
        }
    }

    private fun displayName(uri: Uri): String {
        val name = runCatching {
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) c.getString(0) else null
            }
        }.getOrNull() ?: uri.lastPathSegment
        return safeName(name)
    }

    companion object {
        const val MAX_FILES = 50
        const val MAX_BYTES = 2L * 1024 * 1024 * 1024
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
