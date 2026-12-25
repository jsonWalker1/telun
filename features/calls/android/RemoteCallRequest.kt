package dev.bridgey.android

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Bundle
import android.telecom.PhoneAccountHandle
import android.telecom.TelecomManager
import android.telephony.TelephonyManager

/** How a call requested from a Mac ended up; [wireKind] is what the Mac is told (calls.v1). */
internal enum class RemoteCallResult(val wireKind: String) {
    STARTED("calls.started"),
    CONFIRMATION_REQUIRED("calls.confirmation_required"),
    REJECTED("calls.rejected"),
}

/**
 * A call the Mac asked for. With the user's permission to call directly, and not for an emergency number, it is
 * placed at once; otherwise the user gets a notification and the call is only dialed after they tap it.
 */
internal class RemoteCallRequest(private val context: Context) {
    /** [account]: the SIM to call from (dual SIM); null lets the phone choose. */
    fun execute(number: String, directEnabled: Boolean, account: PhoneAccountHandle? = null): RemoteCallResult {
        val digits = normalizedPhoneNumber(number) ?: return RemoteCallResult.REJECTED
        val mayCallDirectly = directEnabled && !isEmergencyNumber(digits) &&
            context.checkSelfPermission(Manifest.permission.CALL_PHONE) == PackageManager.PERMISSION_GRANTED
        return if (mayCallDirectly) placeCall(digits, account) else askToConfirm(digits, account)
    }

    private fun placeCall(number: String, account: PhoneAccountHandle?): RemoteCallResult = try {
        // Checked again here, where the call happens: the user may have revoked it since execute() decided.
        if (context.checkSelfPermission(Manifest.permission.CALL_PHONE) != PackageManager.PERMISSION_GRANTED) {
            return RemoteCallResult.REJECTED
        }
        val extras = Bundle().apply { account?.let { putParcelable(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE, it) } }
        context.getSystemService(TelecomManager::class.java).placeCall(Uri.fromParts("tel", number, null), extras)
        RemoteCallResult.STARTED
    } catch (failure: Exception) {
        RemoteCallResult.REJECTED
    }

    private fun askToConfirm(number: String, account: PhoneAccountHandle?): RemoteCallResult {
        val notifications = context.getSystemService(NotificationManager::class.java)
        if (!notifications.areNotificationsEnabled()) return RemoteCallResult.REJECTED
        notifications.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, "Call requests", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "Calls requested from a trusted ${ProductName.DISPLAY} device"
            },
        )
        val confirm = Intent(context, ConfirmCallActivity::class.java)
            .setData(Uri.fromParts("tel", number, null)) // a PendingIntent of its own for each number
            .putExtra("number", number)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        account?.let { confirm.putExtra(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE, it) }
        val tap = PendingIntent.getActivity(context, number.hashCode(), confirm, PendingIntent.FLAG_IMMUTABLE)
        val dialAction = Notification.Action.Builder(
            Icon.createWithResource(context, android.R.drawable.sym_action_call), "Open dialer", tap,
        ).build()
        notifications.notify(
            NOTIFICATION_ID,
            Notification.Builder(context, CHANNEL_ID)
                .setSmallIcon(R.drawable.ic_bridgey_notification)
                .setContentTitle("Call requested from Mac")
                .setContentText(number)
                .setContentIntent(tap)
                .setAutoCancel(true)
                .addAction(dialAction)
                .build(),
        )
        return RemoteCallResult.CONFIRMATION_REQUIRED
    }

    /** When the system cannot say, the number is treated as an emergency number: never dialed without a tap. */
    private fun isEmergencyNumber(number: String): Boolean =
        runCatching { context.getSystemService(TelephonyManager::class.java).isEmergencyNumber(number) }.getOrDefault(true)

    private companion object {
        const val CHANNEL_ID = "bridgey_call_requests"
        const val NOTIFICATION_ID = 41_770
    }
}
