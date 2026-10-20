package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Discovery flapping is merged before it reaches the persistent log (diagnostics only). */
class PresenceDebouncerTest {
    private val a = "25b15cab"
    private val b = "fdc4c4d5"

    private fun found(peer: String) = PresenceChange(peer, "peer_found", "ipv4_private", 1)
    private fun lost(peer: String) = PresenceChange(peer, "peer_lost", "none", 0)

    @Test fun aFlappingPeerIsRecordedOnceThenAsOneSummaryWithCountSpanAndFinalState() {
        val d = PresenceDebouncer(quietMs = 30_000, maxWindowMs = 300_000)
        assertEquals(listOf(PresenceRecord.Change(lost(a), 0)), d.offer(listOf(lost(a)), 0))
        val written = (1..15).flatMap { d.offer(listOf(if (it % 2 == 1) found(a) else lost(a)), it * 4_000L) }
        assertEquals(emptyList<PresenceRecord>(), written)
        assertEquals(30_000L, d.nextFlushDelayMs(60_000))
        assertEquals(emptyList<PresenceRecord>(), d.flushDue(89_999))
        assertEquals(listOf(PresenceRecord.Flapping(a, 15, 8, 7, 0, 56_000, found(a))), d.flushDue(90_000))
        assertNull(d.nextFlushDelayMs(90_000))
    }

    @Test fun continuousFlappingWritesASummaryAtMostOncePerWindow() {
        val d = PresenceDebouncer(quietMs = 30_000, maxWindowMs = 300_000)
        val written = d.offer(listOf(lost(a)), 0).toMutableList()
        for (i in 1..300) {
            val t = i * 4_000L
            written += d.flushDue(t) + d.offer(listOf(if (i % 2 == 1) found(a) else lost(a)), t)
        }
        val summaries = written.filterIsInstance<PresenceRecord.Flapping>()
        assertEquals(1 + summaries.size, written.size)
        assertEquals(3, summaries.size)
        val counted = summaries.sumOf { it.changes } + d.flushAll(1_200_000).filterIsInstance<PresenceRecord.Flapping>().sumOf { it.changes }
        assertEquals(300, counted)
    }

    @Test fun peersAreDebouncedIndependently() {
        val d = PresenceDebouncer(quietMs = 30_000, maxWindowMs = 300_000)
        assertEquals(listOf(PresenceRecord.Change(lost(a), 0), PresenceRecord.Change(lost(b), 0)), d.offer(listOf(lost(a), lost(b)), 0))
        assertEquals(emptyList<PresenceRecord>(), d.offer(listOf(found(a)), 4_000))
        assertEquals(emptyList<PresenceRecord>(), d.offer(listOf(found(a)), 8_000))
        assertEquals(
            listOf(PresenceRecord.Flapping(a, 2, 2, 0, 0, 4_000, found(a)), PresenceRecord.Change(found(b), 0)),
            d.offer(listOf(found(b)), 40_000),
        )
    }

    @Test fun aStableChangeAfterAQuietPeriodIsRecordedAtOnce() {
        val d = PresenceDebouncer(quietMs = 30_000, maxWindowMs = 300_000)
        d.offer(listOf(found(a)), 0)
        assertEquals(listOf(PresenceRecord.Change(lost(a), 0)), d.offer(listOf(lost(a)), 30_000))
        assertEquals(listOf(PresenceRecord.Change(found(a), 0)), d.offer(listOf(found(a)), 600_000))
    }

    @Test fun aRealChangeSoonAfterAnotherIsNotLostOnlyDelayed() {
        val d = PresenceDebouncer(quietMs = 30_000, maxWindowMs = 300_000)
        d.offer(listOf(lost(a)), 0)
        assertEquals(emptyList<PresenceRecord>(), d.offer(listOf(found(a)), 5_000))
        assertEquals(listOf(PresenceRecord.Change(found(a), 30_000)), d.flushDue(35_000))
        d.offer(listOf(lost(a)), 20_000)
        assertEquals(
            listOf(PresenceRecord.Change(lost(a), 180_000), PresenceRecord.Change(found(a), 0)),
            d.offer(listOf(found(a)), 200_000),
        )
    }

    @Test fun flushAllWritesEverythingHeld() {
        val d = PresenceDebouncer(quietMs = 30_000, maxWindowMs = 300_000)
        d.offer(listOf(lost(a)), 0)
        d.offer(listOf(found(a)), 1_000)
        assertEquals(listOf(PresenceRecord.Change(found(a), 1_000)), d.flushAll(2_000))
        assertEquals(emptyList<PresenceRecord>(), d.flushAll(3_000))
    }
}
