package dev.bridgey.android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent

// QR PAIRING V1 PHASE 2 - heads-up notifications while Bridgey is in the background and pairing needs the
// user or has finished (docs/QR_PAIRING_V1.md §10.3). Never the check code or anything from the QR (N10):
// notifications can appear on the lock screen.

internal object QrPairingNotifications {
    /** Set by MainActivity: while it is visible, the screen itself says everything. */
    @Volatile var appVisible = false

    private const val CHANNEL_ID = "bridgey.qr.pairing"
    private const val NOTIFICATION_ID = 4_210

    /** Title and text for a background notification, or null for none (pure, tested). */
    fun text(state: QrPhoneState): Pair<String, String>? = when (state) {
        is QrPhoneState.CheckCode -> "Click Accept on ${state.macName}" to "${state.macName} is asking whether to pair with this phone."
        is QrPhoneState.ConfirmReplace -> "Replace pairing with ${state.macName}?" to "Open ${ProductName.DISPLAY} to finish re-pairing."
        is QrPhoneState.Paired -> "Paired with ${state.macName}" to "${ProductName.DISPLAY} is connected."
        is QrPhoneState.Failed -> QrPhoneCopy.make(state).title to "Open ${ProductName.DISPLAY} for details."
        else -> null
    }

    fun update(context: Context, state: QrPhoneState) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        manager.cancel(NOTIFICATION_ID)
        val (title, body) = text(state) ?: return
        if (appVisible || (state is QrPhoneState.Failed && state.outcome == QrPhoneOutcome.CANCELLED)) return
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, "Pairing", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "Shows when pairing with a Mac needs you or has finished"
            },
        )
        val open = PendingIntent.getActivity(
            context, NOTIFICATION_ID,
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val notification = Notification.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_bridgey_notification)
            .setContentTitle(title)
            .setContentText(body)
            .setCategory(Notification.CATEGORY_STATUS)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(
                Notification.Builder(context, CHANNEL_ID).setSmallIcon(R.drawable.ic_bridgey_notification).setContentTitle("${ProductName.DISPLAY} pairing").build(),
            )
            .setContentIntent(open)
            .setAutoCancel(true)
            .build()
        runCatching { manager.notify(NOTIFICATION_ID, notification) }
    }
}

/** TLS-30: a Mac said it forgot this phone. While the app is visible its device card says it; otherwise one notification. */
internal object ForgottenThereNotification {
    private const val CHANNEL_ID = "bridgey.qr.pairing"
    private const val NOTIFICATION_ID = 4_211

    fun show(context: Context, macName: String) {
        if (QrPairingNotifications.appVisible) return
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, "Pairing", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "Shows when pairing with a Mac needs you or has finished"
            },
        )
        val open = PendingIntent.getActivity(
            context, NOTIFICATION_ID,
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val notification = Notification.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_bridgey_notification)
            .setContentTitle("$macName forgot this phone")
            .setContentText("It won't connect until you pair them again.")
            .setCategory(Notification.CATEGORY_STATUS)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setContentIntent(open)
            .setAutoCancel(true)
            .build()
        runCatching { manager.notify(NOTIFICATION_ID, notification) }
    }
}
