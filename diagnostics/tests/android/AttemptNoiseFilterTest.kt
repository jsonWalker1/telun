package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Per-attempt events of an unreachable peer are summarised before they reach the log (diagnostics only). */
class AttemptNoiseFilterTest {
    private val mac = "fdc4c4d5"
    private val other = "ff185f1a"
    /** One failed dial cycle as the phone records it (measured overnight). */
    private val cycle = listOf("connect" to "attempt_started", "attempt" to "route", "connect" to "tcp_failed",
        "attempt" to "finished", "reconnect" to "scheduled", "reconnect" to "attempt")

    private fun run(filter: AttemptNoiseFilter, peer: String, cycles: Int, from: Long, every: Long): Pair<Int, List<AttemptNoiseFilter.Summary>> {
        var written = 0
        val summaries = mutableListOf<AttemptNoiseFilter.Summary>()
        repeat(cycles) { i ->
            cycle.forEach { (category, event) ->
                val decision = filter.offer(category, event, peer, from + i * every)
                if (decision.write) written++
                summaries += decision.summaries
            }
        }
        return written to summaries
    }

    @Test fun theFirstAttemptsAreWrittenInFullThenOnlyCountedAndSummarised() {
        val filter = AttemptNoiseFilter(detailedAttempts = 3, summaryEveryMs = 600_000)
        val (written, summaries) = run(filter, mac, cycles = 280, from = 0, every = 100_000)
        assertEquals(3 * cycle.size, written)
        assertEquals(46, summaries.size)
        assertTrue(summaries.all { it.reason == "periodic" && it.peer == mac })
        val reconnected = filter.offer("session", "authenticated", mac, 28_000_000)
        assertTrue(reconnected.write)
        assertEquals(listOf("connected"), reconnected.summaries.map { it.reason })
        assertEquals((280 - 3) * cycle.size, (summaries + reconnected.summaries).sumOf { it.suppressed })
        assertEquals(277, (summaries + reconnected.summaries).sumOf { it.attempts })
    }

    @Test fun afterASuccessTheNextOutageIsDetailedAgain() {
        val filter = AttemptNoiseFilter()
        run(filter, mac, 10, 0, 1_000)
        filter.offer("link", "recovered", mac, 20_000)
        assertEquals(3 * cycle.size, run(filter, mac, 3, 30_000, 1_000).first)
    }

    @Test fun outagesSessionsAndPeerlessEventsAreAlwaysWrittenAndPeersAreIndependent() {
        val filter = AttemptNoiseFilter()
        run(filter, mac, 20, 0, 1_000)
        listOf("session" to "lost", "link" to "outage_started", "heartbeat" to "timeout", "discovery" to "peer_found").forEach { (c, e) ->
            assertTrue(e, filter.offer(c, e, mac, 30_000).write)
        }
        assertTrue(filter.offer("connect", "tcp_failed", null, 30_000).write)
        assertEquals(3 * cycle.size, run(filter, other, 3, 30_000, 1_000).first)
    }

    @Test fun pauseWritesWhatWasSuppressed() {
        val filter = AttemptNoiseFilter()
        run(filter, mac, 5, 0, 1_000)
        val summaries = filter.flushAll(10_000)
        assertEquals(listOf("stopped"), summaries.map { it.reason })
        assertEquals(2 * cycle.size, summaries.single().suppressed)
        assertTrue(filter.flushAll(11_000).isEmpty())
    }

    @Test fun theDiagnosticsRecorderAppliesTheFilter() {
        val diagnostics = BridgeyDiagnostics(limit = 500, mono = { 0L })
        repeat(10) { cycle.forEach { (c, e) -> diagnostics.record(c, e, peer = mac) } }
        assertEquals(3 * cycle.size, diagnostics.snapshot().size)
        diagnostics.record("session", "authenticated", peer = mac)
        assertEquals(listOf("attempts_suppressed", "authenticated"), diagnostics.snapshot().takeLast(2).map { it.event })
    }
}
