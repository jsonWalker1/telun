package dev.telun.android

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.app.usage.UsageStatsManager
import android.content.Context
import android.os.Build
import android.os.PowerManager

/**
 * What the system lets this process do right now, for the events where "why did it go quiet" is the
 * question (heartbeat timeout, session lost, app start). Categories only: no package names, no
 * addresses. Every read is guarded, a failing one becomes `unknown`.
 */
internal object AppStateSnapshot {
    fun facts(context: Context): Map<String, Any?> {
        val power = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
        return linkedMapOf(
            "importance" to runCatching { importance() }.getOrDefault("unknown"),
            "batteryExempt" to runCatching { power?.isIgnoringBatteryOptimizations(context.packageName) }.getOrNull(),
            "doze" to runCatching { power?.isDeviceIdleMode }.getOrNull(),
            "powerSave" to runCatching { power?.isPowerSaveMode }.getOrNull(),
            "standbyBucket" to runCatching { standbyBucket(context) }.getOrDefault("unknown"),
            "notificationsEnabled" to runCatching {
                (context.getSystemService(Context.NOTIFICATION_SERVICE) as android.app.NotificationManager).areNotificationsEnabled()
            }.getOrNull(),
        )
    }

    /** Device header for the start event; the model is hardware, not a person. */
    fun device(): Map<String, Any?> = mapOf(
        "manufacturer" to Build.MANUFACTURER.lowercase(), "model" to Build.MODEL, "osRelease" to Build.VERSION.RELEASE,
        "buildSha" to BuildConfig.GIT_SHA, "locale" to java.util.Locale.getDefault().toLanguageTag(),
    )

    /** How the previous process ended, as the system recorded it (Android 11+; the release floor is 12). */
    fun previousExit(context: Context): String = runCatching {
        val am = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val info = am.getHistoricalProcessExitReasons(context.packageName, 0, 1).firstOrNull() ?: return "no_history"
        exitToken(info.reason)
    }.getOrDefault("unknown")

    internal fun exitToken(reason: Int): String = when (reason) {
        ApplicationExitInfo.REASON_EXIT_SELF -> "exit_self"
        ApplicationExitInfo.REASON_SIGNALED -> "signaled"
        ApplicationExitInfo.REASON_LOW_MEMORY -> "low_memory"
        ApplicationExitInfo.REASON_CRASH -> "crash"
        ApplicationExitInfo.REASON_CRASH_NATIVE -> "crash_native"
        ApplicationExitInfo.REASON_ANR -> "anr"
        ApplicationExitInfo.REASON_INITIALIZATION_FAILURE -> "init_failure"
        ApplicationExitInfo.REASON_PERMISSION_CHANGE -> "permission_change"
        ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE -> "excessive_resource_usage"
        ApplicationExitInfo.REASON_USER_REQUESTED -> "user_requested"
        ApplicationExitInfo.REASON_USER_STOPPED -> "user_stopped"
        ApplicationExitInfo.REASON_DEPENDENCY_DIED -> "dependency_died"
        ApplicationExitInfo.REASON_OTHER -> "other"
        else -> "unknown"
    }

    private fun importance(): String {
        val info = ActivityManager.RunningAppProcessInfo()
        ActivityManager.getMyMemoryState(info)
        return when {
            info.importance <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND -> "foreground"
            info.importance <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND_SERVICE -> "foreground_service"
            info.importance <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_VISIBLE -> "visible"
            info.importance <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_SERVICE -> "service"
            info.importance <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_CACHED -> "cached"
            else -> "gone"
        }
    }

    private fun standbyBucket(context: Context): String {
        val manager = context.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
        val bucket = manager.appStandbyBucket
        return when (bucket) {
            UsageStatsManager.STANDBY_BUCKET_ACTIVE -> "active"
            UsageStatsManager.STANDBY_BUCKET_WORKING_SET -> "working_set"
            UsageStatsManager.STANDBY_BUCKET_FREQUENT -> "frequent"
            UsageStatsManager.STANDBY_BUCKET_RARE -> "rare"
            UsageStatsManager.STANDBY_BUCKET_RESTRICTED -> "restricted"
            5 -> "exempted" // hidden constant: the system exempts the app (for example a foreground service app on some builds)
            50 -> "never"
            else -> "bucket_$bucket"
        }
    }
}
