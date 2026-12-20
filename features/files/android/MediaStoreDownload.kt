package dev.bridgey.android

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Environment
import android.provider.MediaStore
import java.io.OutputStream

/** A received file written through MediaStore.Downloads into Download/Telun[/folder], pending until [commit]. */
internal class MediaStoreDownload(context: Context, displayName: String, mimeType: String, folder: String?) : ReceiveSink {
    private val resolver = context.contentResolver
    private val uri: Uri
    private val output: OutputStream

    init {
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, displayName)
            put(MediaStore.Downloads.MIME_TYPE, mimeType.take(255))
            put(MediaStore.Downloads.RELATIVE_PATH,
                "${Environment.DIRECTORY_DOWNLOADS}/${ProductName.DISPLAY}" + (folder?.let { "/$it" } ?: ""))
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            ?: error("Could not allocate download")
        output = resolver.openOutputStream(uri, "w") ?: run {
            resolver.delete(uri, null, null)
            error("Could not open download")
        }
    }

    override fun write(bytes: ByteArray) = output.write(bytes)

    override fun commit(): String {
        output.flush()
        output.close()
        resolver.update(uri, ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }, null, null)
        return uri.toString()
    }

    override fun discard() {
        runCatching { output.close() }
        resolver.delete(uri, null, null)
    }

    companion object {
        /** Whether Download/Telun/<name>/ already holds something (a folder send never merges). */
        fun folderExists(context: Context, name: String): Boolean = runCatching {
            val base = "${Environment.DIRECTORY_DOWNLOADS}/${ProductName.DISPLAY}/$name/"
            context.contentResolver.query(
                MediaStore.Downloads.EXTERNAL_CONTENT_URI, arrayOf(MediaStore.Downloads._ID),
                "${MediaStore.Downloads.RELATIVE_PATH} = ? OR ${MediaStore.Downloads.RELATIVE_PATH} LIKE ?",
                arrayOf(base, "$base%"), null,
            )?.use { it.count > 0 } ?: false
        }.getOrDefault(false)
    }
}
