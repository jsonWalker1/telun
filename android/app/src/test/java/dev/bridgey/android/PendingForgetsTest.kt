package dev.bridgey.android

import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** TLS-30 (security review S1/S3, code review F1/F2/F4): a Forget that waits for its notice always runs, once, and never removes a newer pairing. */
class PendingForgetsTest {
    private val mac = "abcdefab-1111-4aaa-8bbb-cccccccccccc"
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val generation = AtomicLong(1)
    private val forgotten = Collections.synchronizedList(mutableListOf<String>())
    private val outcomes = Collections.synchronizedList(mutableListOf<String>())
    private val done = CountDownLatch(1)
    private val forgets = PendingForgets(scope, { generation.get() }, { forgotten += it; done.countDown() }, { _, o -> outcomes += o; if (o == "superseded") done.countDown() },
        timeoutMillis = 300)
    private val release = CountDownLatch(1)

    @After fun tearDown() { release.countDown(); scope.cancel() }

    @Test fun aSendThatBlocksForeverDoesNotHoldTheForget() {
        val started = System.nanoTime()
        assertTrue(forgets.start(mac, { release.await(); true }, { true }))
        assertTrue("the Forget ran although the write never returned", done.await(5, TimeUnit.SECONDS))
        assertEquals(listOf(mac), forgotten)
        assertEquals(listOf("timed_out"), outcomes)
        assertTrue(TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - started) < 2_000)
    }

    @Test fun theForgetRunsAsSoonAsTheMacClosesTheSession() {
        val open = AtomicBoolean(true)
        forgets.start(mac, { open.set(false); true }, { open.get() })
        assertTrue(done.await(5, TimeUnit.SECONDS))
        assertEquals(listOf("closed_there"), outcomes)
    }

    @Test fun theForgetRunsWhenTheServiceStopsFirst() {
        forgets.start(mac, { true }, { true })
        scope.cancel()
        assertTrue(done.await(5, TimeUnit.SECONDS))
        assertEquals(listOf(mac), forgotten)
        assertEquals(listOf("stopped"), outcomes)
    }

    @Test fun aSecondTapWhileItWaitsDoesNothing() {
        assertTrue(forgets.start(mac, { true }, { true }))
        assertFalse(forgets.start(mac, { true }, { true }))
        assertTrue(done.await(5, TimeUnit.SECONDS))
        Thread.sleep(400)
        assertEquals(listOf(mac), forgotten)
    }

    @Test fun aNewPairingInTheMeantimeIsNotRemoved() {
        forgets.start(mac, { true }, { true })
        generation.incrementAndGet()   // a QR pairing of the same Mac while the Forget waited
        assertTrue(done.await(5, TimeUnit.SECONDS))
        assertTrue(forgotten.isEmpty())
        assertEquals(listOf("superseded"), outcomes)
    }

    @Test fun aRefusedNoticeIsRecordedAndTheForgetStillRuns() {
        forgets.start(mac, { false }, { true })
        assertTrue(done.await(5, TimeUnit.SECONDS))
        assertEquals(listOf(mac), forgotten)
        assertTrue(outcomes.containsAll(listOf("not_sent", "timed_out")))
    }
}
