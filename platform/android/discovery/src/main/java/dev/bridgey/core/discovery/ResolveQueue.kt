package dev.bridgey.core.discovery

/**
 * One-at-a-time resolve queue (TLN-0013/0014): before Android 14 NsdManager fails a second concurrent
 * resolve with FAILURE_ALREADY_ACTIVE instead of queueing it. Pure state, so NsdDiscoveryService keeps
 * the OS calls and this can be unit tested.
 *
 * Every started resolve gets a token. Only the callback or timeout carrying the active token may end
 * it: a late callback of a resolve that already timed out (or of one from before [clear]) is stale and
 * changes nothing — not the active resolve, its timeout, the retry state, nor what starts next.
 * Not thread-safe; the owner synchronizes.
 */
internal class ResolveQueue<T>(private val key: (T) -> String, private val maxRetries: Int) {
    sealed interface End {
        /** The token is not the active resolve: ignore the callback entirely. */
        data object Stale : End
        /** The active resolve ended; nothing to retry. */
        data object Done : End
        /** The active resolve ended busy; offer it again after a delay for this 1-based [attempt]. */
        data class Retry(val attempt: Int) : End
    }

    private val queue = ArrayDeque<T>()
    private val attempts = HashMap<String, Int>()
    private var lastToken = 0L

    /** Token of the resolve in flight, or null when none is. */
    var activeToken: Long? = null
        private set

    fun offer(item: T) {
        if (queue.none { key(it) == key(item) }) queue.addLast(item)
    }

    /** The next resolve to start with its token, or null while one is in flight or nothing is queued. */
    fun next(): Pair<Long, T>? {
        if (activeToken != null) return null
        val item = queue.removeFirstOrNull() ?: return null
        val token = ++lastToken
        activeToken = token
        return token to item
    }

    /** The resolve [token] timed out. False (nothing changed) if it is no longer the active one. */
    fun timedOut(token: Long): Boolean {
        if (token != activeToken) return false
        activeToken = null
        return true
    }

    /** The resolve [token] of [item] called back; [busy] = FAILURE_ALREADY_ACTIVE. */
    fun finished(token: Long, item: T, busy: Boolean): End {
        if (token != activeToken) return End.Stale
        activeToken = null
        val name = key(item)
        if (!busy) {
            attempts.remove(name)
            return End.Done
        }
        val attempt = (attempts[name] ?: 0) + 1
        if (attempt > maxRetries) {
            attempts.remove(name) // gave up: a later discovery of this service starts with a full budget
            return End.Done
        }
        attempts[name] = attempt
        return End.Retry(attempt)
    }

    /** Drops queue, retry state and the active resolve. Tokens keep counting, so older callbacks stay stale. */
    fun clear() {
        queue.clear()
        attempts.clear()
        activeToken = null
    }

    internal fun attemptsFor(name: String): Int? = attempts[name]
    internal val queued: Int get() = queue.size
}
