package dev.bridgey.android

/**
 * The actions a notification offered the Mac, kept so that a tap on the Mac can run the phone's own action. Each is found by
 * its token and only together with the notification it came from. A notification's actions are replaced as a set, and when
 * more than [capacity] are kept the oldest go first.
 */
internal class ForwardedActionStore<A>(private val capacity: Int = DEFAULT_CAPACITY) {
    private class Entry<A>(val notificationId: String, val action: A)

    private val byToken = LinkedHashMap<String, Entry<A>>()
    private val tokensByNotification = HashMap<String, List<String>>()

    val size: Int get() = byToken.size

    /** Forgets what [notificationId] offered before and keeps [actions] (token to action) instead. */
    fun replace(notificationId: String, actions: List<Pair<String, A>>) {
        remove(notificationId)
        actions.forEach { (token, action) -> byToken[token] = Entry(notificationId, action) }
        tokensByNotification[notificationId] = actions.map { it.first }
        while (byToken.size > capacity) byToken.remove(byToken.keys.first())
    }

    /** The action behind [token], when it belongs to [notificationId]; a token of another notification finds nothing. */
    fun find(notificationId: String, token: String): A? =
        byToken[token]?.takeIf { it.notificationId == notificationId }?.action

    /** An action that ran is not offered again. */
    fun used(token: String) {
        byToken.remove(token)
    }

    /** Everything [notificationId] offered. */
    fun remove(notificationId: String) {
        tokensByNotification.remove(notificationId).orEmpty().forEach(byToken::remove)
    }

    companion object {
        const val DEFAULT_CAPACITY = 2_048
    }
}

/** What a tap on the Mac does with a stored action. */
internal enum class ActionPlan {
    /** A reply was asked for, but the action takes no text. Nothing happens. */
    REFUSED,

    /** Answer, decline or hang up through the call controller. */
    SYSTEM_CALL,

    /** Send the typed text through the action's remote input. */
    REPLY,

    /** Fire the action's own intent. */
    TAP,
}

internal fun planAction(isSystemCall: Boolean, takesText: Boolean, replyText: String?): ActionPlan = when {
    replyText != null && !takesText -> ActionPlan.REFUSED
    isSystemCall -> ActionPlan.SYSTEM_CALL
    replyText != null -> ActionPlan.REPLY
    else -> ActionPlan.TAP
}
