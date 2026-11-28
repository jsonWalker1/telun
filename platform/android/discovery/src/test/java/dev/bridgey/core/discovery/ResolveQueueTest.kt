package dev.bridgey.core.discovery

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** TLN-0013/0014: one resolve at a time; only the active token may end a resolve. */
class ResolveQueueTest {
    private fun queue() = ResolveQueue<String>({ it }, maxRetries = 2)

    @Test fun lateCallbackOfTimedOutResolveDoesNotEndTheNextOne() {
        val q = queue()
        q.offer("A"); q.offer("B"); q.offer("C")
        val (tokenA, a) = q.next()!!
        assertEquals("A", a)
        assertTrue(q.timedOut(tokenA))
        val (tokenB, b) = q.next()!!
        assertEquals("B", b)

        // A's callback arrives late, busy or not: nothing about B or the queue changes.
        assertEquals(ResolveQueue.End.Stale, q.finished(tokenA, "A", busy = true))
        assertEquals(ResolveQueue.End.Stale, q.finished(tokenA, "A", busy = false))
        assertEquals(tokenB, q.activeToken)
        assertNull("no second resolve may start while B is in flight", q.next())
        assertNull(q.attemptsFor("A"))
        assertEquals(1, q.queued)
        assertFalse("A's timeout cannot fire again either", q.timedOut(tokenA))

        // B still ends its own lifecycle, then C starts.
        assertEquals(ResolveQueue.End.Done, q.finished(tokenB, "B", busy = false))
        assertEquals("C", q.next()!!.second)
    }

    @Test fun timeoutOfAFinishedResolveDoesNotEndTheNextOne() {
        val q = queue()
        q.offer("A"); q.offer("B")
        val (tokenA, _) = q.next()!!
        assertEquals(ResolveQueue.End.Done, q.finished(tokenA, "A", busy = false))
        val (tokenB, _) = q.next()!!
        assertFalse(q.timedOut(tokenA))
        assertEquals(tokenB, q.activeToken)
    }

    @Test fun callbackFromBeforeClearIsStale() {
        val q = queue()
        q.offer("A")
        val (tokenA, _) = q.next()!!
        q.clear()
        q.offer("B")
        val (tokenB, _) = q.next()!!
        assertEquals(ResolveQueue.End.Stale, q.finished(tokenA, "A", busy = true))
        assertEquals(tokenB, q.activeToken)
    }

    @Test fun busyFailureRetriesThenGivesUpAndForgetsTheAttempts() {
        val q = queue()
        for (attempt in 1..2) {
            q.offer("A")
            val (token, _) = q.next()!!
            assertEquals(ResolveQueue.End.Retry(attempt), q.finished(token, "A", busy = true))
            assertEquals(attempt, q.attemptsFor("A"))
        }
        q.offer("A")
        val (token, _) = q.next()!!
        assertEquals(ResolveQueue.End.Done, q.finished(token, "A", busy = true))
        assertNull("exhausted retries must not leave a spent budget behind", q.attemptsFor("A"))

        // A later discovery of the same service starts with a full retry budget.
        q.offer("A")
        val (again, _) = q.next()!!
        assertEquals(ResolveQueue.End.Retry(1), q.finished(again, "A", busy = true))
    }

    @Test fun successClearsTheAttempts() {
        val q = queue()
        q.offer("A")
        val (t1, _) = q.next()!!
        q.finished(t1, "A", busy = true)
        q.offer("A")
        val (t2, _) = q.next()!!
        assertEquals(ResolveQueue.End.Done, q.finished(t2, "A", busy = false))
        assertNull(q.attemptsFor("A"))
    }

    @Test fun duplicateNamesAreQueuedOnce() {
        val q = queue()
        q.offer("A"); q.offer("A")
        assertEquals(1, q.queued)
    }
}
