package dev.bridgey.android

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri

/**
 * What a received file does when tapped or handed on: the same on Home, on the Received screen and
 * from notifications (ux 2026-11-22: a tap opens the file or Received, never a folder).
 */
object ReceivedFileActions {
    enum class Opened { OPENED, GONE, NO_APP, NEEDS_CONFIRM }

    private val installers = setOf("apk", "apks", "xapk", "apkm")
    private const val APK_MIME = "application/vnd.android.package-archive"

    /** Installable apps are never opened by a single tap: Received asks first. */
    fun isInstaller(file: RecentFile): Boolean =
        file.mimeType == APK_MIME || file.name.substringAfterLast('.', "").lowercase() in installers

    fun exists(context: Context, file: RecentFile): Boolean =
        runCatching { context.contentResolver.openFileDescriptor(Uri.parse(file.uri), "r")?.close() }.isSuccess

    private fun viewIntent(file: RecentFile): Intent =
        Intent(Intent.ACTION_VIEW).setDataAndType(Uri.parse(file.uri), file.mimeType)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)

    /** The user chose an app for this type ("Always"), so it opens without asking. */
    fun hasDefault(context: Context, file: RecentFile): Boolean {
        val resolved = context.packageManager.resolveActivity(viewIntent(file), PackageManager.MATCH_DEFAULT_ONLY) ?: return false
        val pkg = resolved.activityInfo.packageName
        return pkg != "android" && pkg != "com.android.intentresolver" && !resolved.activityInfo.name.endsWith("ResolverActivity")
    }

    /** Google's app for a document (PDF: Drive; Word, Excel, PowerPoint: Docs, Sheets, Slides), when installed. */
    fun googleApp(context: Context, file: RecentFile): String? {
        val ext = file.name.substringAfterLast('.', "").lowercase()
        val pkg = when {
            file.mimeType == "application/pdf" || ext == "pdf" -> "com.google.android.apps.docs"
            ext in setOf("doc", "docx", "odt", "rtf") -> "com.google.android.apps.docs.editors.docs"
            ext in setOf("xls", "xlsx", "ods", "csv") -> "com.google.android.apps.docs.editors.sheets"
            ext in setOf("ppt", "pptx", "odp") -> "com.google.android.apps.docs.editors.slides"
            else -> return null
        }
        return pkg.takeIf { context.packageManager.resolveActivity(viewIntent(file).setPackage(pkg), 0) != null }
    }

    /**
     * Opens [file]: the user's default app when they set one; else, with [googleApps], Google's app
     * for a document; else Android's own picker. Photos and videos always use the default.
     */
    fun open(context: Context, file: RecentFile, googleApps: Boolean, confirmed: Boolean = false): Opened {
        if (!exists(context, file)) return Opened.GONE
        if (isInstaller(file) && !confirmed) return Opened.NEEDS_CONFIRM
        val intent = viewIntent(file)
        if (googleApps && !hasDefault(context, file)) {
            googleApp(context, file)?.let { pkg ->
                if (runCatching { context.startActivity(Intent(intent).setPackage(pkg)) }.isSuccess) return Opened.OPENED
            }
        }
        return try {
            context.startActivity(intent)
            Opened.OPENED
        } catch (_: ActivityNotFoundException) {
            Opened.NO_APP
        }
    }

    /** The user's escape from any default: always Android's picker. */
    fun openWith(context: Context, file: RecentFile) {
        context.startActivity(Intent.createChooser(viewIntent(file), "Open ${file.name} with").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    fun share(context: Context, files: List<RecentFile>) {
        if (files.isEmpty()) return
        val uris = files.map { Uri.parse(it.uri) }
        val type = files.map { it.mimeType }.distinct().singleOrNull() ?: "*/*"
        val send = if (uris.size == 1) {
            Intent(Intent.ACTION_SEND).setType(type).putExtra(Intent.EXTRA_STREAM, uris[0])
        } else {
            Intent(Intent.ACTION_SEND_MULTIPLE).setType(type).putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(uris))
        }
        send.clipData = ClipData.newRawUri(null, uris[0]).apply { uris.drop(1).forEach { addItem(ClipData.Item(it)) } }
        send.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        context.startActivity(Intent.createChooser(send, null).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    /** Download/Telun (or a received folder inside it) in the files app the user chose. */
    fun showInFiles(context: Context, subfolder: String? = null) {
        context.startActivity(
            Intent().setClass(context, OpenReceivedFileActivity::class.java)
                .putExtra(OpenReceivedFileActivity.EXTRA_FOLDER, true)
                .putExtra(OpenReceivedFileActivity.EXTRA_SUBFOLDER, subfolder)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        )
    }

    /** Copies [file] to [target] (Save to…). */
    fun copy(context: Context, file: RecentFile, target: Uri): Boolean = runCatching {
        context.contentResolver.openInputStream(Uri.parse(file.uri))!!.use { input ->
            context.contentResolver.openOutputStream(target)!!.use { input.copyTo(it) }
        }
    }.isSuccess
}

/**
 * The app "Show in Files" opens (user 2026-11-22). Google Drive is not one: it shows only what is in
 * the cloud, never this phone's folders.
 */
object FilesApp {
    const val AUTO = "auto"
    const val MY_FILES = "my_files"
    const val GOOGLE_FILES = "google_files"
    const val SYSTEM = "system"

    const val MY_FILES_PACKAGE = "com.sec.android.app.myfiles"
    const val GOOGLE_FILES_PACKAGE = "com.google.android.apps.nbu.files"

    fun installed(context: Context, pkg: String): Boolean =
        runCatching { context.packageManager.getPackageInfo(pkg, 0) }.isSuccess

    /** The choices this phone offers, with their labels. */
    fun choices(context: Context): List<Pair<String, String>> = buildList {
        if (installed(context, MY_FILES_PACKAGE)) add(MY_FILES to "My Files")
        if (installed(context, GOOGLE_FILES_PACKAGE)) add(GOOGLE_FILES to "Files by Google")
        add(SYSTEM to "Files (Android)")
    }

    /** [setting] as an installed app: Auto (and a choice that is gone) means My Files, else Android's. */
    fun resolve(context: Context, setting: String): String = when {
        setting == GOOGLE_FILES && installed(context, GOOGLE_FILES_PACKAGE) -> GOOGLE_FILES
        setting == SYSTEM -> SYSTEM
        installed(context, MY_FILES_PACKAGE) -> MY_FILES
        else -> SYSTEM
    }
}
