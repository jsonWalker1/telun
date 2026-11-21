package dev.bridgey.android

import android.content.Context
import android.content.Intent
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.graphics.drawable.Icon
import android.os.Build

/**
 * Direct Share: each paired Mac is a target in the top row of the system share sheet ("MacBook Pro"),
 * so sharing to it is one tap. Shortcuts follow the trusted list (a forgotten Mac's goes at once).
 */
object DirectShareTargets {
    const val CATEGORY = "dev.bridgey.android.category.SEND_TO_DEVICE"
    private const val PREFIX = "device:"

    fun shortcutId(deviceId: String) = PREFIX + deviceId

    fun deviceId(shortcutId: String?): String? = shortcutId?.takeIf { it.startsWith(PREFIX) }?.removePrefix(PREFIX)

    /** ux 2026-11-21: a connected Mac first (rank 0), then the rest in the trusted list's order. */
    fun ordered(devices: List<TrustedDevice>, connected: Set<String>): List<TrustedDevice> =
        devices.sortedBy { if (it.id in connected) 0 else 1 }

    fun publish(context: Context, devices: List<TrustedDevice>, connected: Set<String> = emptySet()) {
        if (Build.VERSION.SDK_INT < 29) return
        val manager = context.getSystemService(ShortcutManager::class.java) ?: return
        val shortcuts = ordered(devices, connected).take(manager.maxShortcutCountPerActivity.coerceAtMost(4)).mapIndexed { rank, device ->
            ShortcutInfo.Builder(context, shortcutId(device.id))
                .setShortLabel(device.name)
                .setLongLabel("Send to ${device.name}")
                .setIcon(Icon.createWithResource(context, R.drawable.ic_share_target_mac))
                .setCategories(setOf(CATEGORY))
                .setLongLived(true)
                .setRank(rank)
                .setIntent(Intent(Intent.ACTION_DEFAULT).setClass(context, MainActivity::class.java))
                .build()
        }
        runCatching { manager.dynamicShortcuts = shortcuts }
        if (Build.VERSION.SDK_INT < 30) return
        val kept = devices.map { shortcutId(it.id) }.toSet()
        runCatching { manager.removeLongLivedShortcuts(manager.getShortcuts(ShortcutManager.FLAG_MATCH_CACHED).map { it.id }.filter { it !in kept }) }
    }
}
