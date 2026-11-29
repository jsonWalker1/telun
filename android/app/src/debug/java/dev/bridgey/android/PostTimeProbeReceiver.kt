package dev.bridgey.android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Person
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * DEBUG-ONLY diagnostic (RemoteNotification spec, OQ1): does `StatusBarNotification.postTime` grow when
 * the same notification (same id and tag) is updated - also with `setOnlyAlertOnce(true)`, with
 * identical content, with a fixed `when`, on a silent channel and for a MessagingStyle conversation?
 * Each case posts once, posts again 1.5 s later and reads `postTime` back from the system's record
 * (`NotificationManager.getActiveNotifications`, the same record a listener's sbn is copied from).
 * Results go to logcat (tag Bridgey, `POSTTIME_PROBE`); no content leaves the phone. Telun's own
 * listener ignores its own package, so nothing is forwarded to a Mac. Shell only (DUMP).
 *
 *   adb shell am broadcast -a dev.bridgey.diag.POSTTIME_PROBE -n dev.bridgey.android/.PostTimeProbeReceiver
 *   adb logcat -d -s Bridgey | grep POSTTIME_PROBE
 */
class PostTimeProbeReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ACTION) return
        val pending = goAsync()
        Thread {
            try {
                run(context.applicationContext)
            } catch (t: Throwable) {
                android.util.Log.e("Bridgey", "POSTTIME_PROBE failed", t)
            } finally {
                pending.finish()
            }
        }.start()
    }

    private class Case(
        val name: String,
        val channel: String,
        val first: (Notification.Builder) -> Unit,
        val second: (Notification.Builder) -> Unit,
    )

    private fun run(context: Context) {
        val nm = context.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CHANNEL_DEFAULT, "Diagnostics (default)", NotificationManager.IMPORTANCE_DEFAULT))
        nm.createNotificationChannel(NotificationChannel(CHANNEL_LOW, "Diagnostics (silent)", NotificationManager.IMPORTANCE_LOW))
        val fixedWhen = System.currentTimeMillis() - 60_000
        val me = Person.Builder().setName("Me").build()
        val alice = Person.Builder().setName("Alice").build()
        val cases = listOf(
            Case("update_text", CHANNEL_DEFAULT, { it.setContentText("one") }, { it.setContentText("two") }),
            Case("update_text_onlyAlertOnce", CHANNEL_DEFAULT,
                { it.setContentText("one").setOnlyAlertOnce(true) }, { it.setContentText("two").setOnlyAlertOnce(true) }),
            Case("same_content", CHANNEL_DEFAULT, { it.setContentText("same") }, { it.setContentText("same") }),
            Case("same_content_onlyAlertOnce", CHANNEL_DEFAULT,
                { it.setContentText("same").setOnlyAlertOnce(true) }, { it.setContentText("same").setOnlyAlertOnce(true) }),
            Case("fixed_when", CHANNEL_DEFAULT,
                { it.setContentText("one").setWhen(fixedWhen).setShowWhen(true) },
                { it.setContentText("two").setWhen(fixedWhen).setShowWhen(true) }),
            Case("silent_channel_update", CHANNEL_LOW, { it.setContentText("one") }, { it.setContentText("two") }),
            Case("messaging_onlyAlertOnce", CHANNEL_DEFAULT,
                { it.setOnlyAlertOnce(true).setStyle(Notification.MessagingStyle(me).addMessage("one", System.currentTimeMillis(), alice)) },
                {
                    it.setOnlyAlertOnce(true).setStyle(
                        Notification.MessagingStyle(me)
                            .addMessage("one", System.currentTimeMillis() - 1_500, alice)
                            .addMessage("two", System.currentTimeMillis(), alice),
                    )
                }),
        )
        android.util.Log.i("Bridgey", "POSTTIME_PROBE start device=${android.os.Build.MANUFACTURER} ${android.os.Build.MODEL} sdk=${android.os.Build.VERSION.SDK_INT}")
        cases.forEachIndexed { index, case ->
            val id = BASE_ID + index
            val sentFirst = post(context, nm, id, case.channel, case.first)
            val first = readBack(nm, id, notBefore = null)
            Thread.sleep(UPDATE_DELAY_MS) // also keeps well under the system's per-app update rate limit
            val sentSecond = post(context, nm, id, case.channel, case.second)
            val second = readBack(nm, id, notBefore = first)
            val delta = if (first != null && second != null) second - first else null
            android.util.Log.i(
                "Bridgey",
                "POSTTIME_PROBE case=${case.name} postTime1=$first postTime2=$second delta=${delta ?: "n/a"} " +
                    "grew=${delta != null && delta > 0} lag1=${first?.minus(sentFirst) ?: "n/a"} lag2=${second?.minus(sentSecond) ?: "n/a"}",
            )
            nm.cancel(TAG, id)
            Thread.sleep(300)
        }
        android.util.Log.i("Bridgey", "POSTTIME_PROBE done")
    }

    /** Posts and returns the wall-clock time just before `notify`. */
    private fun post(context: Context, nm: NotificationManager, id: Int, channel: String, configure: (Notification.Builder) -> Unit): Long {
        val builder = Notification.Builder(context, channel)
            .setSmallIcon(android.R.drawable.stat_notify_more)
            .setContentTitle("Telun postTime probe")
        configure(builder)
        val sentAt = System.currentTimeMillis()
        nm.notify(TAG, id, builder.build())
        return sentAt
    }

    /**
     * The system record's postTime once the post has been enqueued (notify is asynchronous). With
     * [notBefore], waits up to 2 s for a different value; an unchanged postTime is reported as is.
     */
    private fun readBack(nm: NotificationManager, id: Int, notBefore: Long?): Long? {
        var last: Long? = null
        repeat(20) {
            last = nm.activeNotifications.firstOrNull { it.id == id && it.tag == TAG }?.postTime
            if (last != null && (notBefore == null || last != notBefore)) return last
            Thread.sleep(100)
        }
        return last
    }

    private companion object {
        const val ACTION = "dev.bridgey.diag.POSTTIME_PROBE"
        const val TAG = "posttime-probe"
        const val BASE_ID = 7_700
        const val UPDATE_DELAY_MS = 1_500L
        const val CHANNEL_DEFAULT = "diag.posttime.default"
        const val CHANNEL_LOW = "diag.posttime.low"
    }
}
