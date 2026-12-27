package dev.telun.android

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Restarts the Telun foreground service after a device reboot and after an update of the app (audit 2026-12-26, C-15:
 * an update kills the process and START_STICKY does not survive a package replace, so the phone stayed offline until the
 * app was opened), so discovery/pairing/Photo Sync resume without the user reopening the app. TelunApplication.onCreate
 * has already run and turned Telun on if it was on before; the start rule is the service's own (C-18: a secondary user
 * or work profile must not start it, or Android crashes the app because the service stops before startForeground).
 */
class BootCompletedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val telun = context.applicationContext as? TelunApplication ?: return
        if (!shouldRestartConnectionService(intent?.action, telun.isPrimaryUser, telun.isTelunEnabled)) return
        context.startForegroundService(Intent(context, TelunConnectionService::class.java))
    }
}

/** Both actions are exempt from Android 12's limit on foreground-service starts from the background. */
internal val connectionServiceRestartActions = setOf(Intent.ACTION_BOOT_COMPLETED, Intent.ACTION_MY_PACKAGE_REPLACED)

internal fun shouldRestartConnectionService(action: String?, isPrimaryUser: Boolean, isTelunEnabled: Boolean): Boolean =
    action in connectionServiceRestartActions && shouldStartConnectionService(isPrimaryUser, isTelunEnabled)
