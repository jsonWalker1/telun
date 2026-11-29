package dev.bridgey.android

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import androidx.core.content.FileProvider
import java.io.File

/**
 * PROD-30 (A): Android 8–9 have no MediaStore.Downloads, so a received file is written straight to
 * Download/Telun with WRITE_EXTERNAL_STORAGE (asked in the app, never in the background). Without
 * that permission this phone tells its Macs that files are off and refuses offers with
 * files.rejected; it never closes the session over it.
 *
 * Every name here comes from the peer: the folder is already checked by [FolderPaths], the file
 * name is a sanitized leaf, and the result must still resolve under Download/Telun.
 */
internal object LegacyDownloads {
    const val PERMISSION = Manifest.permission.WRITE_EXTERNAL_STORAGE

    /** Whether this phone saves received files through this path (Android 8–9). */
    val applies: Boolean get() = Build.VERSION.SDK_INT < Build.VERSION_CODES.Q

    /** Whether received files can be saved: always on Android 10+, with the permission on 8–9. */
    fun canReceive(context: Context): Boolean =
        !applies || context.checkSelfPermission(PERMISSION) == PackageManager.PERMISSION_GRANTED

    @Suppress("DEPRECATION")
    private fun root(): File =
        File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS), ProductName.DISPLAY)

    /** Whether Download/Telun/<name>/ already exists (a folder send never merges). */
    fun folderExists(name: String): Boolean = File(root(), name).exists()

    /** A new, empty file in Download/Telun[/folder] under a name nothing else has ("photo (1).jpg"). */
    fun create(folder: String?, name: String): File {
        val root = root().canonicalFile
        val dir = (folder?.let { File(root, it) } ?: root).canonicalFile
        check(dir == root || dir.path.startsWith(root.path + File.separator)) { "Folder outside Download/Telun" }
        check(dir.isDirectory || dir.mkdirs()) { "Could not create Download/Telun" }
        for (attempt in 0 until 1000) {
            val candidate = File(dir, candidateName(name, attempt))
            check(candidate.canonicalFile.parentFile == dir) { "Name outside Download/Telun" }
            if (candidate.createNewFile()) return candidate
        }
        error("No free name in Download/Telun")
    }

    /** The name to try on [attempt]: the name itself, then "photo (1).jpg"; never ".", ".." or hidden. */
    fun candidateName(name: String, attempt: Int): String {
        val leaf = if (name.startsWith(".")) "_$name" else name
        if (attempt == 0) return leaf
        val dot = leaf.lastIndexOf('.').takeIf { it > 0 } ?: leaf.length
        return "${leaf.substring(0, dot)} ($attempt)${leaf.substring(dot)}"
    }

    /** What the rest of the app holds: a content:// Uri others can be granted (file:// is refused on 7+). */
    fun uri(context: Context, file: File): Uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)

    /** A finished file is announced to the media index, so Files and Gallery show it. */
    fun publish(context: Context, file: File, mimeType: String) {
        MediaScannerConnection.scanFile(context, arrayOf(file.path), arrayOf(mimeType), null)
    }
}
