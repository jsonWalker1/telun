package dev.telun.android

import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ThreadLocalRandom
import java.util.concurrent.atomic.AtomicLong
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * N1: [PairAgainList] is touched from the reset coroutine, from every authentication that completes and from the UI.
 *
 * Limits of this test, stated honestly: it is a PROBABILISTIC stress test. Many threads hammer the four operations
 * and nothing may throw (a missing monitor shows up as `ConcurrentModificationException` or a corrupted
 * `LinkedHashMap`) and the observable state must stay well-formed. A pass does not prove the absence of every race
 * and does not check interleaving order; the guarantee comes from every method holding the object's monitor.
 * Atomicity ACROSS two calls (for example `pairedAgain` followed by `names`, as the coordinator publishes it) is not
 * provided and not tested.
 */
class PairAgainListConcurrencyTest {
    private val ids = (1..16).map { i -> "%08x-0000-4000-8000-%012x".format(i, i) }

    private fun anyId(r: ThreadLocalRandom): String {
        val id = ids[r.nextInt(ids.size)]
        return if (r.nextBoolean()) id.uppercase() else id // the same device under another spelling
    }

    @Test
    fun manyThreadsMayCallEveryOperationWithoutExceptionOrACorruptState() {
        val list = PairAgainList()
        val threads = 8
        val perThread = 60_000 // 480,000 operations in total
        val failures = ConcurrentLinkedQueue<Throwable>()
        val operations = AtomicLong()
        val start = CountDownLatch(1)
        val workers = (0 until threads).map { n ->
            Thread {
                val r = ThreadLocalRandom.current()
                start.await()
                try {
                    repeat(perThread) {
                        when (r.nextInt(10)) {
                            0, 1, 2 -> {
                                val paired = (0 until r.nextInt(1, 5)).associate { anyId(r) to "Mac ${r.nextInt(3)}" } // equal names
                                val blocked = paired.keys.filter { r.nextInt(3) == 0 }.toSet()
                                list.record(paired, blocked)
                            }
                            3, 4, 5, 6 -> list.pairedAgain(anyId(r))
                            7, 8 -> {
                                val names = list.names()
                                if (names != names.sorted()) throw AssertionError("names() must be sorted: $names")
                            }
                            else -> if (r.nextInt(50) == 0) list.clear() else list.names()
                        }
                        operations.incrementAndGet()
                    }
                } catch (t: Throwable) {
                    failures.add(t)
                }
            }.apply { name = "pair-again-stress-$n"; start() }
        }
        start.countDown()
        workers.forEach { it.join(120_000) }
        assertTrue("a worker did not finish", workers.none { it.isAlive })
        assertEquals("every operation ran", (threads * perThread).toLong(), operations.get())
        assertTrue("no operation may fail under concurrency: ${failures.firstOrNull()}", failures.isEmpty())

        // The state is still well-formed and the list still behaves deterministically afterwards.
        val names = list.names()
        // record() keeps the spelling of the id it is given (pairedAgain matches by UUID value), and this test feeds both
        // spellings of every id, so up to two entries per device can legitimately coexist here. In the app the ids come
        // from one registry and have one spelling.
        assertTrue("at most one entry per device and spelling: $names", names.size <= ids.size * 2)
        list.clear()
        assertEquals(emptyList<String>(), list.names())
        list.record(mapOf(ids[0] to "Mac", ids[1] to "Mac"), emptySet())
        assertEquals("two devices with the same name stay two entries", listOf("Mac", "Mac"), list.names())
        list.pairedAgain(ids[0].uppercase())
        assertEquals(listOf("Mac"), list.names())
    }
}
