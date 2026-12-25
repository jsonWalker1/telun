package dev.telun.android

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Restarts the Telun foreground service after a device reboot, so discovery/pairing/Photo Sync
 * resume without the user having to manually reopen the app first. Only acts if Telun was
 * already turned on before the reboot — TelunConnectionService itself checks isTelunEnabled
 * again on startup, but reading the preference here first avoids waking the process for nothing
 * when Telun was off.
 */
class BootCompletedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action != Intent.ACTION_BOOT_COMPLETED) return
        val enabled = context.getSharedPreferences("telun", Context.MODE_PRIVATE)
            .getBoolean("telun_enabled", true)
        if (!enabled) return
        context.startForegroundService(Intent(context, TelunConnectionService::class.java))
    }
}
