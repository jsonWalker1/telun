package dev.bridgey.android

import android.app.Person
import android.content.Context
import android.content.Intent
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.graphics.Bitmap
import android.graphics.Canvas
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

    /**
     * Pushed, not just set: the share sheet ranks a target by how recently its shortcut was pushed or used,
     * and a set list has no score (the Mac was published but never shown). The first, connected Mac is pushed
     * last, so it is the newest. A Mac that is gone loses its shortcut here.
     */
    fun publish(context: Context, devices: List<TrustedDevice>, connected: Set<String> = emptySet()) {
        if (Build.VERSION.SDK_INT < 30) return
        val manager = context.getSystemService(ShortcutManager::class.java) ?: return
        val ranked = ordered(devices, connected).take(manager.maxShortcutCountPerActivity.coerceAtMost(4))
        val keep = ranked.map { shortcutId(it.id) }.toSet()
        runCatching { manager.removeDynamicShortcuts(manager.dynamicShortcuts.map { it.id }.filter { it !in keep }) }
        ranked.withIndex().reversed().forEach { (rank, device) ->
            runCatching { manager.pushDynamicShortcut(shortcut(context, device, rank)) }
        }
        val kept = devices.map { shortcutId(it.id) }.toSet()
        runCatching { manager.removeLongLivedShortcuts(manager.getShortcuts(ShortcutManager.FLAG_MATCH_CACHED).map { it.id }.filter { it !in kept }) }
    }

    /** A share to [deviceId] was made through its target: tell the system, so the sheet keeps it near the top. */
    fun reportUsed(context: Context, deviceId: String) {
        runCatching { context.getSystemService(ShortcutManager::class.java)?.reportShortcutUsed(shortcutId(deviceId)) }
    }

    /**
     * A bitmap, not the vector resource: Samsung's share sheet drops a target whose icon is a vector (the one
     * that did show, Link to Windows' PC, has a bitmap).
     */
    private fun icon(context: Context): Icon {
        val drawable = checkNotNull(context.getDrawable(R.drawable.ic_share_target_mac))
        val size = 192
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        drawable.setBounds(0, 0, size, size)
        drawable.draw(Canvas(bitmap))
        return Icon.createWithBitmap(bitmap)
    }

    private fun shortcut(context: Context, device: TrustedDevice, rank: Int): ShortcutInfo =
        ShortcutInfo.Builder(context, shortcutId(device.id))
            .setShortLabel(device.name)
            .setLongLabel("Send to ${device.name}")
            .setIcon(icon(context))
            .setCategories(setOf(CATEGORY))
            .setPerson(Person.Builder().setName(device.name).setKey(shortcutId(device.id)).setImportant(true).build())
            .setLongLived(true)
            .setRank(rank)
            .setIntent(Intent(Intent.ACTION_DEFAULT).setClass(context, MainActivity::class.java))
            .build()
}
