package dev.bridgey.android

/**
 * Media Continuity: a `media.remote.action` is executed at most once per (sender Mac, requestId).
 *
 * Today the Mac sends every command with a fresh requestId and never retries, and a TCP session
 * already drops a repeated messageId. This is the guard for a command that reaches the phone twice
 * by another way (a later second transport, a resend after a reconnect): `toggle` executed twice
 * would undo itself. The protocol is unchanged - a repeated request gets the SAME ack (accepted +
 * reason) the first execution produced, never a new "duplicate" meaning.
 *
 * The outcome of a request is final, failures included: a duplicate of a failed request gets that
 * failure again and is not executed (a sender that wants another try sends a new requestId). A
 * duplicate that arrives while the first one is still executing gets no ack of its own - the first
 * execution answers. Bounded: at most [capacity] entries, each kept [ttlMs]. Thread-safe.
 */
internal class MediaActionIdempotency(
    val capacity: Int = 64,
    val ttlMs: Long = 120_000,
    private val now: () -> Long,
) {
    /** What one execution answered: exactly the fields of `media.remote.action.ack`. */
    data class Outcome(val accepted: Boolean, val reason: String?)

    sealed class Result {
        /** Executed now (the first time). */
        data class Executed(val outcome: Outcome) : Result()
        /** Seen before and finished: answer with the stored outcome, do not execute. */
        data class Replayed(val outcome: Outcome) : Result()
        /** Seen before and still executing: no ack from this delivery, do not execute. */
        object InProgress : Result()
    }

    private class Entry(val atMs: Long, var outcome: Outcome?)

    /** Insertion order = age (oldest first). */
    private val entries = LinkedHashMap<Pair<String, String>, Entry>()

    /**
     * Runs [execute] the first time (sender, requestId) is seen. The outcome is stored only once
     * [execute] has returned; if it throws, the request counts as failed ("execution_failed").
     */
    fun handle(sender: String, requestId: String, execute: () -> Pair<Boolean, String?>): Result {
        val key = sender to requestId
        synchronized(this) {
            prune()
            entries[key]?.let { entry ->
                return entry.outcome?.let { Result.Replayed(it) } ?: Result.InProgress
            }
            entries[key] = Entry(now(), null)
            while (entries.size > capacity) entries.remove(entries.keys.first())
        }
        val outcome = runCatching(execute).getOrNull()?.let { (accepted, reason) -> Outcome(accepted, reason) }
            ?: Outcome(false, "execution_failed")
        synchronized(this) { entries[key]?.outcome = outcome }
        return Result.Executed(outcome)
    }

    @Synchronized fun size(): Int {
        prune()
        return entries.size
    }

    private fun prune() {
        val cutoff = now() - ttlMs
        val iterator = entries.values.iterator()
        while (iterator.hasNext()) {
            if (iterator.next().atMs <= cutoff) iterator.remove() else break // oldest first
        }
    }
}
