package dev.bridgey.android

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class DiagnosticLogTest {
    @get:Rule val folder = TemporaryFolder()

    private fun directory() = File(folder.root, "diagnostics")

    private fun history(log: DiagnosticLog): List<JSONObject> {
        assertTrue(log.flush())
        return log.read().events
    }

    @Test fun eventsArePersistedAndSurviveARestart() {
        val firstLog = DiagnosticLog(directory())
        val first = BridgeyDiagnostics(log = firstLog, runId = "run00001")
        first.recordStart("1.0", "test")
        first.record("session", "lost", "heartbeat", peer = "ff185f1a-aaaa", session = "0a1b2c3d")
        assertTrue(firstLog.flush())

        val restartedLog = DiagnosticLog(directory())
        val second = BridgeyDiagnostics(log = restartedLog, runId = "run00002")
        second.recordStart("1.0", "test")
        val events = history(restartedLog)

        assertEquals(listOf("run00001", "run00001", "run00002"), events.map { it.getString("run") })
        val lost = events[1]
        assertEquals("lost", lost.getString("ev"))
        assertEquals("heartbeat", lost.getString("out"))
        assertEquals("ff185f1a", lost.getString("peer"))
        val started = events[2].getJSONObject("data")
        assertEquals("run00001", started.getString("previousRun"))
        assertEquals("ended_without_stop", started.getString("previousRunEnd"))
        assertTrue(started.getLong("previousRunLastEventAtMs") > 1_700_000_000_000L)
    }

    @Test fun firstRunHasNoHistory() {
        val log = DiagnosticLog(directory())
        BridgeyDiagnostics(log = log).recordStart("1.0", "test")
        assertEquals("no_history", history(log).single().getJSONObject("data").getString("previousRunEnd"))
    }

    @Test fun rotationKeepsTheTotalSizeBounded() {
        val config = DiagnosticLogConfig(eventFileBytes = 2_000, eventFiles = 3, incidentFileBytes = 1_000, incidentFiles = 2)
        val log = DiagnosticLog(directory(), config)
        val diagnostics = BridgeyDiagnostics(log = log)
        repeat(500) { diagnostics.record("session", "lost", "heartbeat", peer = "peer$it", attempts = it) }
        assertTrue(log.flush())

        val files = directory().listFiles().orEmpty()
        assertEquals(setOf("events.jsonl", "events.1.jsonl", "events.2.jsonl", "incidents.jsonl", "incidents.1.jsonl"), files.map { it.name }.toSet())
        files.filter { it.name.startsWith("events") }.forEach { assertTrue(it.length() <= config.eventFileBytes) }
        assertTrue(files.sumOf { it.length() } <= config.totalBytes)
        // Oldest first, newest kept, older ones discarded and reported as such.
        val events = log.read().events
        assertEquals(499, events.last().getInt("attempts"))
        assertEquals(events.map { it.getInt("attempts") }.sorted(), events.map { it.getInt("attempts") })
        assertTrue(log.status().getBoolean("olderEventsMayBeDiscarded"))
        assertTrue(log.status().getInt("rotationsThisRun") > 0)
    }

    @Test fun aFailedRotationNeverDeletesMoreHistory() {
        val config = DiagnosticLogConfig(eventFileBytes = 1_000, eventFiles = 3, incidentFileBytes = 100_000, incidentFiles = 2)
        val log = DiagnosticLog(directory(), config)
        val diagnostics = BridgeyDiagnostics(log = log)
        repeat(20) { diagnostics.record("transfer", "send_started", attempts = it) } // two full rotations
        assertTrue(log.flush())
        fun eventFiles() = directory().listFiles().orEmpty().map { it.name }.filter { it.startsWith("events") }.toSet()
        val before = eventFiles()
        assertTrue(directory().setWritable(false)) // renames now fail
        repeat(20) { diagnostics.record("transfer", "send_started") }
        assertTrue(log.flush())
        assertTrue(directory().setWritable(true))
        repeat(20) { diagnostics.record("transfer", "send_started") } // latched: no further rotation
        assertTrue(log.flush())
        assertEquals(before, eventFiles()) // the store_error line may create incidents.jsonl later
        val status = log.status()
        assertTrue(status.getBoolean("rotationFailed"))
        assertTrue(status.getLong("writeErrorsThisRun") > 0)
        assertTrue(log.read().events.any { it.optInt("attempts", -1) == 0 || it.optInt("attempts", -1) > 0 })
    }

    @Test fun incidentsOutliveTheBusierEventChannel() {
        val config = DiagnosticLogConfig(eventFileBytes = 1_500, eventFiles = 2, incidentFileBytes = 5_000, incidentFiles = 2)
        val log = DiagnosticLog(directory(), config)
        val diagnostics = BridgeyDiagnostics(log = log)
        diagnostics.record("link", "outage_started", "host_unreachable", peer = "fdc4c4d5")
        repeat(200) { diagnostics.record("transfer", "send_started") }
        assertTrue(log.flush())
        val read = log.read()
        assertFalse(read.events.any { it.getString("ev") == "outage_started" })
        assertTrue(read.incidents.any { it.getString("ev") == "outage_started" })
        assertFalse(read.incidents.any { it.getString("cat") == "transfer" })
        diagnostics.record("session", "ended_before_auth", "connect_timeout")
        assertTrue(log.flush())
        assertFalse(log.read().incidents.any { it.getString("ev") == "ended_before_auth" })
    }

    @Test fun concurrentWritersProduceOnlyWholeLines() {
        val log = DiagnosticLog(directory(), DiagnosticLogConfig(queueLimit = 10_000))
        val diagnostics = BridgeyDiagnostics(log = log)
        // A plain event: per-attempt events (connect/attempt_started) would be summarised by AttemptNoiseFilter.
        val threads = (1..8).map { t -> Thread { repeat(250) { diagnostics.record("transport", "write_test", peer = "peer000$t", attempts = it) } } }
        threads.forEach(Thread::start)
        threads.forEach(Thread::join)
        assertTrue(log.flush())
        val read = log.read()
        assertEquals(0, read.corruptLines)
        assertEquals(2_000, read.events.size)
        assertEquals((1L..2_000L).toList(), read.events.map { it.getLong("seq") }.sorted())
    }

    @Test fun aTornLastLineIsSkippedAndNeverHidesOlderOrNewerLines() {
        val log = DiagnosticLog(directory())
        BridgeyDiagnostics(log = log, runId = "run00001").record("session", "authenticated", peer = "ff185f1a")
        assertTrue(log.flush())
        // A crash in the middle of a write.
        File(directory(), "events.jsonl").appendText("""{"v":1,"ts":"2026-10-15T11:""")

        val restarted = DiagnosticLog(directory())
        assertEquals("run00001", restarted.previousRun?.getString("run"))
        BridgeyDiagnostics(log = restarted, runId = "run00002").record("session", "lost", "heartbeat")
        assertTrue(restarted.flush())
        val read = restarted.read()
        assertEquals(1, read.corruptLines)
        assertEquals(listOf("authenticated", "lost"), read.events.map { it.getString("ev") })
    }

    @Test fun aDiskErrorIsCountedAndNeverThrown() {
        directory().writeText("not a directory") // the log directory cannot be created
        val log = DiagnosticLog(directory())
        val diagnostics = BridgeyDiagnostics(log = log)
        diagnostics.record("session", "lost", "heartbeat")
        assertTrue(log.flush())
        assertTrue(log.flush()) // the store_error event recorded from the writer thread
        val status = log.status()
        assertTrue(status.getLong("writeErrorsThisRun") >= 1)
        assertTrue(diagnostics.snapshot().any { it.category == "diagnostics" && it.event == "store_error" })
        assertEquals(1, diagnostics.snapshot().count { it.event == "store_error" }) // once per run, no loop
        assertTrue(diagnostics.persistentLogJson().has("status"))
    }

    @Test fun exportContainsHistoryIncidentsAndMetadata() {
        val log = DiagnosticLog(directory())
        val diagnostics = BridgeyDiagnostics(log = log)
        diagnostics.recordStart("1.0", "test")
        diagnostics.record("heartbeat", "timeout", peer = "ff185f1a", data = mapOf("sinceLastReceivedMs" to 30_034L))
        val export = diagnostics.persistentLogJson()
        assertTrue(export.getBoolean("available"))
        assertEquals(2, export.getJSONArray("history").length())
        assertEquals(2, export.getJSONArray("incidents").length())
        val status = export.getJSONObject("status")
        assertEquals(DiagnosticLogConfig().totalBytes, status.getJSONObject("limits").getLong("totalBytes"))
        assertEquals(0, status.getInt("corruptLinesSkipped"))
        assertEquals(30_034L, export.getJSONArray("history").getJSONObject(1).getJSONObject("data").getLong("sinceLastReceivedMs"))
        assertEquals(JSONObject().put("available", false).put("reason", "not_configured").toString(), BridgeyDiagnostics().persistentLogJson().toString())
    }

    @Test fun attemptsAreCorrelatedAcrossStagesPerPeer() {
        val log = DiagnosticLog(directory())
        val diagnostics = BridgeyDiagnostics(log = log)
        var mono = 1_000L
        val shadow = RetryShadow(
            store = InMemoryStore(), writes = DiagnosticWriteCounter(), diagnosticsTotal = { diagnostics.recordedTotal },
            record = { event, outcome, peer, attempts -> diagnostics.record("shadow", event, outcome, peer = peer, attempts = attempts, kind = DiagnosticEvent.KIND_PREDICTION) },
            now = { 0L }, jitter = { 0.0 }, mono = { mono },
            onAttempt = { entry ->
                diagnostics.record("attempt", entry.event, entry.result, peer = entry.peer, durationMs = entry.durationMs,
                    attempt = entry.n, session = entry.session, data = entry.facts)
            },
        )
        val phone = shadow.attemptStarted("phone-aaaa", RetryTrigger.BACKOFF, "ipv4_private")
        val work = shadow.attemptStarted("workmac-b", RetryTrigger.PRESENCE, "hostname")
        mono += 5_000
        shadow.attemptFailed("workmac-b", LinkReason.HOST_UNREACHABLE, identityMismatch = false, attempt = work)
        shadow.attemptTransport("phone-aaaa", phone)
        shadow.attemptAuthenticated("phone-aaaa", phone, "0a1b2c3d")
        mono += 100
        shadow.active("phone-aaaa", phone)
        shadow.attemptRoute("phone-aaaa", phone, AttemptRoute("wifi", "socket_local_address")) // after the result

        val attempts = history(log).filter { it.getString("cat") == "attempt" }
        val failed = attempts.single { it.getString("peer") == "workmac-" }
        assertEquals(work, failed.getInt("attempt"))
        assertEquals("failed", failed.getString("out"))
        assertEquals("host_unreachable", failed.getJSONObject("data").getString("reason"))
        assertEquals(5_000L, failed.getLong("durationMs"))
        assertFalse(failed.getJSONObject("data").has("transportMs")) // a failed TCP connect is not a session failure
        val active = attempts.filter { it.getString("peer") == "phone-aa" }
        assertEquals(listOf("finished", "route"), active.map { it.getString("ev") })
        assertTrue(active.all { it.getInt("attempt") == phone && it.getString("session") == "0a1b2c3d" })
        assertEquals("active", active[0].getString("out"))
        assertEquals("wifi", active[1].getJSONObject("data").getString("route"))
        assertNotEquals(phone, work)
    }

    @Test fun predictionsAreMarkedAndNeverMixedWithObservations() {
        val log = DiagnosticLog(directory())
        val diagnostics = BridgeyDiagnostics(log = log)
        val shadow = RetryShadow(
            store = InMemoryStore(), writes = DiagnosticWriteCounter(), diagnosticsTotal = { diagnostics.recordedTotal },
            record = { event, outcome, peer, attempts -> diagnostics.record("shadow", event, outcome, peer = peer, attempts = attempts, kind = DiagnosticEvent.KIND_PREDICTION) },
            now = { 0L }, jitter = { 0.0 }, mono = { 0L },
            onAttempt = { entry -> diagnostics.record("attempt", entry.event, entry.result, peer = entry.peer, attempt = entry.n, data = entry.facts) },
        )
        repeat(6) {
            val n = shadow.attemptStarted("phone-aaaa", RetryTrigger.BACKOFF)
            shadow.attemptFailed("phone-aaaa", LinkReason.CONNECT_TIMEOUT, identityMismatch = false, attempt = n)
        }
        val events = history(log)
        val predictions = events.filter { it.getString("kind") == "prediction" }
        assertTrue(predictions.isNotEmpty())
        assertTrue(predictions.all { it.getString("cat") == "shadow" })
        assertTrue(events.filter { it.getString("cat") == "attempt" }.all { it.getString("kind") == "observed" })
        assertTrue(events.filter { it.getString("cat") == "attempt" }.none { it.getJSONObject("data").has("predicted") })
    }

    @Test fun addressesHostnamesAndObjectsNeverReachTheLog() {
        val log = DiagnosticLog(directory())
        val diagnostics = BridgeyDiagnostics(log = log)
        diagnostics.record("connect", "tcp_failed", "failed to connect to /192.168.0.221 (port 42458)", data = mapOf(
            "host" to "Android_AYYHWO9Q.local.",
            "v6" to "fe80::e475:6dff:fe82:25c6",
            "object" to listOf("private"),
        ))
        assertTrue(log.flush())
        val raw = directory().listFiles().orEmpty().joinToString("\n") { it.readText() }
        listOf("192.168", "AYYHWO9Q", "fe80", "e475", "private").forEach { assertFalse(it, raw.contains(it, ignoreCase = true)) }
        val line = log.read().events.single()
        assertEquals("redacted", line.getString("out"))
        assertEquals("redacted", line.getJSONObject("data").getString("host"))
        assertFalse(line.getJSONObject("data").has("object"))
        // A clock time is not an address.
        diagnostics.record("app", "started", data = mapOf("time" to "11:44:53", "v6full" to "2a02:8308:6092:1c00:0:0:0:39"))
        assertTrue(log.flush())
        val second = log.read().events.last().getJSONObject("data")
        assertEquals("11_44_53", second.getString("time"))
        assertEquals("redacted", second.getString("v6full"))
        assertNull(line.optJSONObject("object"))
    }

    private class InMemoryStore : ShadowStore {
        val values = mutableMapOf<String, String>()
        override fun all(): Map<String, String> = values.toMap()
        override fun save(key: String, value: String) { values[key] = value }
        override fun remove(key: String) { values.remove(key) }
    }
}
