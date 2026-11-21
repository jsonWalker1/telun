package dev.bridgey.android

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.ComponentName
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.DocumentsContract
import android.widget.Toast

object ReceivedFileNotifier {
    private const val CHANNEL_ID = "bridgey_received_files_v1"

    /** [from] is the peer that sent the file (MD-6). */
    fun show(context: Context, name: String, mimeType: String, uri: Uri, from: String) {
        val manager = context.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, "Received files", NotificationManager.IMPORTANCE_DEFAULT).apply {
                description = "Files received from paired ${ProductName.DISPLAY} devices"
            },
        )
        fun open(folder: Boolean, request: Int) = PendingIntent.getActivity(
            context,
            request,
            Intent().setComponent(ComponentName(context, OpenReceivedFileActivity::class.java)).apply {
                data = uri
                putExtra(OpenReceivedFileActivity.EXTRA_MIME_TYPE, mimeType)
                putExtra(OpenReceivedFileActivity.EXTRA_FOLDER, folder)
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val id = uri.toString().hashCode()
        val share = PendingIntent.getActivity(
            context,
            id + 2,
            Intent.createChooser(
                Intent(Intent.ACTION_SEND).setType(mimeType).putExtra(Intent.EXTRA_STREAM, uri)
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION),
                null,
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        // A photo shows itself (thumbnail); tapping opens the file, as on the Mac's notch.
        val thumbnail = if (android.os.Build.VERSION.SDK_INT >= 29) {
            runCatching { context.contentResolver.loadThumbnail(uri, android.util.Size(256, 256), null) }.getOrNull()
        } else null
        // ux 2026-11-21: grouped per Mac, so a batch reads "3 files from MacBook Pro".
        val group = "received:$from"
        manager.notify(
            id,
            Notification.Builder(context, CHANNEL_ID)
                .setGroup(group)
                .setSmallIcon(dev.bridgey.android.R.drawable.ic_bridgey_notification)
                .setColor(Ink.FILAMENT.toInt())
                .setContentTitle(name)
                .setContentText("From $from")
                .setSubText("Download › ${ProductName.DISPLAY}")
                .setLargeIcon(thumbnail)
                .setContentIntent(open(folder = false, request = id))
                .addAction(Notification.Action.Builder(null, "Share", share).build())
                .addAction(Notification.Action.Builder(null, "Show in Files", open(folder = true, request = id + 1)).build())
                .setAutoCancel(true)
                .build(),
        )
        val count = manager.activeNotifications.count { it.notification.group == group && it.id != summaryId(group) }
        if (count >= 2) {
            manager.notify(
                summaryId(group),
                Notification.Builder(context, CHANNEL_ID)
                    .setSmallIcon(dev.bridgey.android.R.drawable.ic_bridgey_notification)
                    .setColor(Ink.FILAMENT.toInt())
                    .setContentTitle(receivedSummary(count, from))
                    .setSubText("Download › ${ProductName.DISPLAY}")
                    .setStyle(Notification.InboxStyle().setSummaryText(receivedSummary(count, from)))
                    .setGroup(group)
                    .setGroupSummary(true)
                    .setGroupAlertBehavior(Notification.GROUP_ALERT_CHILDREN)
                    .setAutoCancel(true)
                    .build(),
            )
        }
    }

    private fun summaryId(group: String) = "summary:$group".hashCode()

    internal fun receivedSummary(count: Int, from: String) = "$count files from $from"
}

class OpenReceivedFileActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val fileUri = intent?.data
        val mimeType = intent?.getStringExtra(EXTRA_MIME_TYPE) ?: "application/octet-stream"
        val wantsFolder = intent?.getBooleanExtra(EXTRA_FOLDER, false) == true
        val folderUri = DocumentsContract.buildDocumentUri(
            "com.android.externalstorage.documents",
            "primary:Download/${ProductName.DISPLAY}",
        )
        val folderIntent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(folderUri, DocumentsContract.Document.MIME_TYPE_DIR)
            addCategory(Intent.CATEGORY_OPENABLE)
            flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK
        }
        val fileIntent = fileUri?.let {
            Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(it, mimeType)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            }
        }
        // Samsung's My Files opens the folder itself; DocumentsUI's folder view is the fallback.
        val myFiles = Intent("samsung.myfiles.intent.action.LAUNCH_MY_FILES")
            .setPackage("com.sec.android.app.myfiles")
            .putExtra("samsung.myfiles.intent.extra.START_PATH",
                      "${android.os.Environment.getExternalStorageDirectory().path}/${android.os.Environment.DIRECTORY_DOWNLOADS}/${ProductName.DISPLAY}")
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        // The file itself first (folder only when asked or when no app opens the file).
        val opened = if (wantsFolder) runCatching { startActivity(myFiles) }.isSuccess || runCatching { startActivity(folderIntent) }.isSuccess
        else fileIntent != null && runCatching { startActivity(fileIntent) }.isSuccess
        if (!opened && !(runCatching { startActivity(folderIntent) }.isSuccess)) {
            Toast.makeText(this, "File saved to Download/${ProductName.DISPLAY}", Toast.LENGTH_LONG).show()
        }
        finish()
    }

    companion object {
        const val EXTRA_MIME_TYPE = "dev.bridgey.android.extra.MIME_TYPE"
        const val EXTRA_FOLDER = "dev.bridgey.android.extra.OPEN_FOLDER"
    }
}
