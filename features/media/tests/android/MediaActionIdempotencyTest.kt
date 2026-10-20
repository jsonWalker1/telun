package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/** P1: a media.remote.action is executed at most once per (sender Mac, requestId). */
class MediaActionIdempotencyTest {
    private val macA = "25b15cab-0000-4000-8000-000000000001"
    private val macB = "fdc4c4d5-0000-4000-8000-000000000002"
    private val request = "6f1c2b3a-0000-4000-8000-00000000000a"
    private var clock = 0L
    private val guard = MediaActionIdempotency(capacity = 4, ttlMs = 120_000, now = { clock })

    private var executions = 0
    private fun play(): Pair<Boolean, String?> { executions++; return true to null }

    @Test fun theFirstRequestIsExecutedExactlyOnce() {
        val result = guard.handle(macA, request, ::play)
        assertEquals(MediaActionIdempotency.Result.Executed(MediaActionIdempotency.Outcome(true, null)), result)
        assertEquals(1, executions)
    }

    @Test fun aRepeatedRequestFromTheSameSenderIsNotExecutedAgain() {
        guard.handle(macA, request, ::play)
        guard.handle(macA, request, ::play)
        guard.handle(macA, request, ::play)
        assertEquals(1, executions)
    }

    @Test fun aRepeatGetsTheSameAcceptedAndReasonAsTheFirstExecution() {
        val first = guard.handle(macA, request) { false to "stale_generation" } as MediaActionIdempotency.Result.Executed
        val repeat = guard.handle(macA, request) { executions++; true to null }
        assertEquals(MediaActionIdempotency.Result.Replayed(first.outcome), repeat)
        assertEquals(MediaActionIdempotency.Outcome(false, "stale_generation"), (repeat as MediaActionIdempotency.Result.Replayed).outcome)
        assertEquals("the repeat of a failed request is not executed", 0, executions)
    }

    @Test fun theSameRequestIdFromAnotherSenderIsAnIndependentRequest() {
        guard.handle(macA, request, ::play)
        val other = guard.handle(macB, request, ::play)
        assertTrue(other is MediaActionIdempotency.Result.Executed)
        assertEquals(2, executions)
    }

    @Test fun aNewRequestIdIsExecutedNormally() {
        guard.handle(macA, request, ::play)
        val next = guard.handle(macA, "6f1c2b3a-0000-4000-8000-00000000000b", ::play)
        assertTrue(next is MediaActionIdempotency.Result.Executed)
        assertEquals(2, executions)
    }

    @Test fun theCacheIsBoundedAndEntriesExpire() {
        (1..6).forEach { guard.handle(macA, "r$it", ::play) }
        assertEquals("at most capacity entries", 4, guard.size())
        assertTrue("the oldest were evicted", guard.handle(macA, "r1", ::play) is MediaActionIdempotency.Result.Executed)
        assertTrue("a recent one is still remembered", guard.handle(macA, "r6", ::play) is MediaActionIdempotency.Result.Replayed)
        clock += 120_000
        assertEquals("expired after ttl", 0, guard.size())
        assertTrue(guard.handle(macA, "r6", ::play) is MediaActionIdempotency.Result.Executed)
        clock += 119_999
        assertTrue("still within ttl", guard.handle(macA, "r6", ::play) is MediaActionIdempotency.Result.Replayed)
    }

    @Test fun aFailureIsNeverAcknowledgedAsSuccess() {
        val thrown = guard.handle(macA, request) { error("controller gone") }
        assertEquals(MediaActionIdempotency.Result.Executed(MediaActionIdempotency.Outcome(false, "execution_failed")), thrown)
        val repeat = guard.handle(macA, request, ::play)
        assertEquals(MediaActionIdempotency.Result.Replayed(MediaActionIdempotency.Outcome(false, "execution_failed")), repeat)
        assertEquals(0, executions)
        val rejected = guard.handle(macA, "r-limit") { false to "rate_limited" } as MediaActionIdempotency.Result.Executed
        assertEquals(MediaActionIdempotency.Outcome(false, "rate_limited"), rejected.outcome)
    }

    @Test fun aRepeatWhileTheFirstIsStillExecutingIsNeitherExecutedNorAnswered() {
        val started = CountDownLatch(1)
        val release = CountDownLatch(1)
        var first: MediaActionIdempotency.Result? = null
        val worker = thread {
            first = guard.handle(macA, request) {
                started.countDown()
                release.await(5, TimeUnit.SECONDS)
                executions++
                true to null
            }
        }
        assertTrue(started.await(5, TimeUnit.SECONDS))
        assertSame("not marked done before execution returned", MediaActionIdempotency.Result.InProgress, guard.handle(macA, request, ::play))
        release.countDown()
        worker.join(5_000)
        assertTrue(first is MediaActionIdempotency.Result.Executed)
        assertEquals(1, executions)
        assertEquals(MediaActionIdempotency.Result.Replayed(MediaActionIdempotency.Outcome(true, null)), guard.handle(macA, request, ::play))
    }
}
