package dev.bridgey.android

// NOTIFICATIONS: ONE TARGET MAC (MD-9)
//
// Android mirrors its notifications to exactly one Mac at a time: the preferred Mac when it is
// eligible, else the routed one, else the first eligible Mac (user decision 2026-11-23: a preferred
// Mac that dropped off Wi-Fi must not swallow every message; still one Mac, never all of them). When
// the preferred Mac returns it becomes the target again: the fallback Mac's copies are cleared and the
// preferred one is reconciled. The wire format is unchanged: the destination is the session a message
// is sent on, the sender is the authenticated session it arrived on.

/**
 * The Mac notifications go to: the preferred Mac, else the routed one, else the [current] target while
 * it is still eligible (so the fallback does not flip with the list's order), else the first eligible.
 */
internal fun notificationTarget(preferredDeviceId: String?, routedDeviceId: String?, eligible: List<String>, current: String? = null): String? =
    preferredDeviceId?.takeIf { it in eligible }
        ?: routedDeviceId?.takeIf { it in eligible }
        ?: current?.takeIf { it in eligible }
        ?: eligible.firstOrNull()

/** Dismiss / dismissMany / action are accepted only from the current target Mac. */
internal fun acceptsNotificationCommand(sender: String?, target: String?): Boolean = sender != null && sender == target

/**
 * Holds the committed notification target and decides, per evaluation, which Mac must be reconciled
 * (it just became the target, or the target reconnected) and which eligible non-target Macs must
 * have this phone's copies cleared (an empty `notifications.sync`). Keyed by session object, so a
 * reconnect counts as new. Sends and command checks read [target], so they never act on a target
 * that was not evaluated here (and therefore cleaned up / reconciled). Thread-safe.
 */
internal class NotificationTargetTracker {
    data class Step(val reconcile: String?, val clear: List<String>)

    /** The committed target: the one Mac notifications go to, or null. */
    @Volatile var target: String? = null
        private set
    private var reconciledSession: Any? = null
    private val clearedSessions = mutableMapOf<String, Any>()

    /** [eligible]: deviceId -> its connected session, for every Mac that may receive notifications. */
    @Synchronized
    fun update(target: String?, eligible: Map<String, Any>): Step {
        clearedSessions.entries.removeAll { (id, session) -> id == target || eligible[id] !== session }
        val clear = eligible.filter { (id, session) -> id != target && clearedSessions[id] !== session }.keys.toList()
        clear.forEach { clearedSessions[it] = eligible.getValue(it) }
        val targetSession = target?.let(eligible::get)
        val reconcile = target?.takeIf { targetSession != null && targetSession !== reconciledSession }
        reconciledSession = targetSession
        this.target = target
        return Step(reconcile, clear)
    }
}

/**
 * Messages that alerted on the phone while no Mac was the target (every Mac offline). The next
 * reconciliation re-posts them as a silent resync like everything else, but marked `missed`, so the
 * Mac can say once "N missed" instead of nothing (2026-11-23). A message that later reaches a Mac
 * live, or goes away on the phone, is no longer missed. Thread-safe; bounded.
 */
internal class MissedNotifications(private val limit: Int = 256) {
    private val ids = linkedSetOf<String>()

    @Synchronized
    fun posted(notificationId: String, hadTarget: Boolean, alerting: Boolean) {
        if (hadTarget) { ids.remove(notificationId); return }
        // A silent update of a message that alerted while offline is still missed.
        if (!alerting || notificationId in ids) return
        ids += notificationId
        while (ids.size > limit) ids.remove(ids.first())
    }

    @Synchronized
    fun removed(notificationId: String) {
        ids.remove(notificationId)
    }

    /** The missed ids, once: a reconciliation that reaches a Mac takes them. */
    @Synchronized
    fun take(): Set<String> = ids.toSet().also { ids.clear() }
}
