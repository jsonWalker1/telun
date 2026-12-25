package dev.telun.android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/**
 * A Mac asks (`phone.enable`) to use Phone & Messages with this phone. A request is only a request: nothing
 * is switched on until the user taps Allow on this phone (the phone is the consent and the permission
 * boundary). One entry per Mac, so a Mac cannot flood the phone; an entry expires after [TTL_MS].
 */
internal class PhoneAppsRequests(
    private val preferences: SharedPreferences? = null,
    private val now: () -> Long = System::currentTimeMillis,
) {
    private val mutable = MutableStateFlow(load())
    private val declinedAt = HashMap<String, Long>() // a Mac that was told no stays quiet for a while

    /** Mac device id to the time of its request, live entries only. */
    val pending: StateFlow<Map<String, Long>> get() = mutable

    /** True when this request is new (or the earlier one expired): show a notification for it. */
    @Synchronized
    fun offer(deviceId: String): Boolean {
        val t = now()
        val live = mutable.value.filterValues { t - it < TTL_MS }
        val isNew = deviceId !in live
        if (!isNew) return false
        if (declinedAt[deviceId]?.let { t - it < COOLDOWN_MS } == true) return false
        publish((live + (deviceId to t)).entries.sortedByDescending { it.value }.take(MAX_ENTRIES).associate { it.key to it.value })
        return true
    }

    /** Ends the request (allowed, or the Mac was forgotten); a Mac that comes back starts fresh. */
    @Synchronized
    fun clear(deviceId: String) {
        declinedAt.remove(deviceId)
        if (deviceId in mutable.value) publish(mutable.value - deviceId)
    }

    /** "Not now" or a refused permission: the request ends and the same Mac cannot ring again for [COOLDOWN_MS]. */
    @Synchronized
    fun decline(deviceId: String) {
        declinedAt[deviceId] = now()
        if (deviceId in mutable.value) publish(mutable.value - deviceId)
    }

    /** The live request of this Mac, if any. */
    fun isPending(deviceId: String): Boolean = mutable.value[deviceId]?.let { now() - it < TTL_MS } == true

    private fun publish(map: Map<String, Long>) {
        mutable.value = map
        preferences?.edit()?.putStringSet(KEY, map.map { "${it.key}|${it.value}" }.toSet())?.apply()
    }

    private fun load(): Map<String, Long> {
        val t = now()
        return preferences?.getStringSet(KEY, null).orEmpty().mapNotNull { entry ->
            val (id, at) = entry.split('|', limit = 2).takeIf { it.size == 2 } ?: return@mapNotNull null
            at.toLongOrNull()?.takeIf { t - it < TTL_MS }?.let { id to it }
        }.toMap()
    }

    companion object {
        const val TTL_MS = 15 * 60 * 1000L
        const val COOLDOWN_MS = 60 * 60 * 1000L
        const val MAX_ENTRIES = 16
        private const val KEY = "requests"
        const val PREFS = "telun_phone_apps_requests"
    }
}

/** The one notification for a request. It names the Mac and what it would reach; Allow happens in the app. */
internal object PhoneAppsRequestNotification {
    const val EXTRA_REQUEST_FROM = "dev.telun.android.extra.PHONE_APPS_REQUEST_FROM"
    private const val CHANNEL_ID = "telun.phone_apps.requests"
    private const val NOTIFICATION_ID = 4_220

    /** Pure copy, shared with the in-app dialog (tested). */
    /** The id prefix tells two Macs with the same name apart. */
    fun title(macName: String, deviceId: String) = "$macName (${deviceId.take(4)}) wants to use Phone & Messages"
    fun body() = "It would see this phone's contacts, calls and texts, and send texts through it. Tap to decide."

    fun show(context: Context, macName: String, deviceId: String) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, "Requests from your Mac", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "Shows when a Mac asks to use a feature that needs your permission on this phone"
            },
        )
        val open = PendingIntent.getActivity(
            context, NOTIFICATION_ID,
            Intent(context, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                .putExtra(EXTRA_REQUEST_FROM, deviceId),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val notification = Notification.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_telun_notification)
            .setContentTitle(title(macName, deviceId))
            .setContentText(body())
            .setStyle(Notification.BigTextStyle().bigText(body()))
            .setCategory(Notification.CATEGORY_STATUS)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(
                Notification.Builder(context, CHANNEL_ID).setSmallIcon(R.drawable.ic_telun_notification)
                    .setContentTitle("${ProductName.DISPLAY} request").build(),
            )
            .setContentIntent(open) // no inline Allow: the decision is made in the unlocked app
            .setAutoCancel(true)
            .build()
        runCatching { manager.notify(NOTIFICATION_ID, notification) }
    }

    fun cancel(context: Context) {
        context.getSystemService(NotificationManager::class.java)?.cancel(NOTIFICATION_ID)
    }
}
