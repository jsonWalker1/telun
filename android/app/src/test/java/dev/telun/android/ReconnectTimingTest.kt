package dev.telun.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException
import java.net.ServerSocket

class ReconnectTimingTest {
    /** Audit C-27: the user's Disconnect pauses automatic dials on both sides until a new session or the user's own Connect. */
    @Test fun `disconnect pauses automatic dials until the user connects`() {
        val source = AppSources.file("PairingCoordinator.kt").readText()
        // Hardware 2026-12-27: sent on the main thread it crashed the app (NetworkOnMainThreadException); now one IO path.
        assertEquals(1, Regex("""current\.send\(Message\(kind = "link\.pause", sessionId = current\.id\)\)""").findAll(source).count())
        assertTrue(source.contains("private fun pauseThenEnd(current: Session) = scope.launch(Dispatchers.IO) {"))
        assertEquals(2, Regex("""\n        pauseThenEnd\(current\)\n""").findAll(source).count())
        assertTrue(source.contains("if (trigger == RetryTrigger.USER) pausedDeviceIds.remove(expectedDeviceId)"))
        assertTrue(source.contains("|| id in pausedDeviceIds // C-27"))
        assertTrue(source.contains("if (deviceId in pausedDeviceIds) return // C-27"))
        assertTrue(source.contains("pausedDeviceIds.remove(id) // C-27: connected again"))
        assertTrue(source.contains("\"link.pause\" -> {"))
    }

    /** Parity with C-10: the phone's TLS listener is opened again after a failure or an unexpected close, while running. */
    @Test fun `a failed or closed phone listener is opened again`() {
        val source = AppSources.file("TlsControlTransport.kt").readText()
        assertTrue(source.contains("return scheduleListenerRestart()"))
        assertTrue(source.contains("if (running && server === listener) {"))
        assertTrue(source.contains("timerExecutor.schedule({ if (running && server == null) start() }, delay, TimeUnit.MILLISECONDS)"))
    }

    /** Audit C-21: an exception in a connection frees its dial slot (the attempt is failed, or cleaned up); slots are canonical. */
    @Test fun `a failing connection never keeps its dial slot`() {
        val source = AppSources.file("TlsControlTransport.kt").readText()
        assertTrue(source.contains("runAttempt(socket, initiatedLocally, expectedPeer, ticket)\n        } catch (failure: Throwable) {"))
        assertTrue(source.contains("registry.attemptFailed(TlsAttemptId(id), TlsEnd.TRANSPORT_FAILED)"))
        assertFalse(source.contains("dialing::remove"))
        assertFalse(source.contains("dialing.add(deviceId)"))
    }

    /** Audit C-26: connection logs carry the kind of address and an id prefix, never an address, a hostname, a device name or an exception message. */
    @Test fun `connection logs carry no address or name`() {
        val source = AppSources.file("PairingCoordinator.kt").readText()
        val logs = Regex("""android\.util\.Log\.[iwde]\("Telun", "(CONNECT|RECONNECT|CONNECTION|KVM|REMOTE)[^\n]*""").findAll(source).map { it.value }.toList()
        assertTrue(logs.isNotEmpty())
        logs.forEach { line ->
            assertFalse(line, line.contains("\$host") || line.contains("peerName") || line.contains("\$name") || line.contains("it.message"))
        }
    }

    /** Audit C-17 (hardware 2026-12-26): a hotspot turned on during a live link is announced: exported receiver + a 15 s recheck. */
    @Test fun `a hotspot turned on during a live link is announced`() {
        val source = AppSources.file("PairingCoordinator.kt").readText()
        assertTrue(source.contains("registerReceiver(tetherReceiver, tether, Context.RECEIVER_EXPORTED)"))
        assertTrue(source.contains("if (running && lastLinkDevices.any { peers.connectedSession(it) == null }) announceHotspotToLinks()"))
        assertTrue(source.contains("startTlsControl()\n        watchHotspot()"))
        assertFalse(source.contains("addAction(TETHER_STATE_CHANGED)"))
    }

    /** Audit C-08: losing mobile data does not end a session over the phone's own hotspot; an unknown address ends it as before. */
    @Test fun `only a session on the lost network ends`() {
        val wifi = java.net.InetAddress.getByName("192.168.0.72")
        val hotspot = java.net.InetAddress.getByName("10.211.63.10")
        val mobile = setOf(java.net.InetAddress.getByName("100.109.34.162"))
        assertFalse(sessionRanOnLostNetwork(hotspot, mobile))
        assertTrue(sessionRanOnLostNetwork(wifi, setOf(wifi)))
        assertTrue(sessionRanOnLostNetwork(wifi, null))
        assertTrue(sessionRanOnLostNetwork(null, mobile))
    }

    /** Review S-1: a new endpoint replaces a pending retry at most once per 30 s per peer (adverts that come and go). */
    @Test fun `a new endpoint skips the backoff at most once per window`() {
        assertTrue(newEndpointBypassAllowed(null, 1_000))
        assertFalse(newEndpointBypassAllowed(1_000, 30_999))
        assertTrue(newEndpointBypassAllowed(1_000, 31_000))
    }

    /** QA RR5: a closed socket's wildcard local address is unknown, so the session ends as before. */
    @Test fun `a wildcard local address counts as unknown`() {
        assertTrue(sessionRanOnLostNetwork(java.net.InetAddress.getByName("0.0.0.0"), setOf(java.net.InetAddress.getByName("100.109.34.162"))))
        assertTrue(sessionRanOnLostNetwork(java.net.InetAddress.getByName("::"), setOf(java.net.InetAddress.getByName("100.109.34.162"))))
    }

    /** Audit C-16: only a session that lived 30 s gets an immediate redial; a shorter one keeps its backoff. */
    @Test fun `a short session keeps its backoff`() {
        assertFalse(redialAtOnceAfterLoss(0))
        assertFalse(redialAtOnceAfterLoss(29_999))
        assertTrue(redialAtOnceAfterLoss(30_000))
        val source = AppSources.file("PairingCoordinator.kt").readText()
        assertEquals(3, Regex("""endSession\(current, reconnectAfterLoss\(current\)\)""").findAll(source).count())
        assertFalse(source.contains("reconnectAttempts::remove)\n            endSession(current, Reconnect.IMMEDIATE)"))
        // Hardware 2026-12-26: reset at every connect, the backoff after short sessions stayed at ~1 s.
        assertFalse(source.contains("reconnectJobs.remove(id)?.cancel()\n        reconnectAttempts.remove(id)\n        failureMessage = null"))
    }

    /** Audit C-06: only an address discovery did not report before counts as new. */
    @Test fun `only a newly discovered endpoint is new`() {
        val before = mapOf("a" to setOf("old.local:42458"), "b" to setOf("10.0.0.5:42458"))
        val now = mapOf("a" to setOf("old.local:42458", "new.local:42458"), "b" to setOf("10.0.0.5:42458"), "c" to setOf("10.0.0.9:42458"))
        assertEquals(mapOf("a" to setOf("new.local:42458"), "c" to setOf("10.0.0.9:42458")), newlyDiscoveredEndpoints(before, now))
        assertEquals(emptyMap<String, Set<String>>(), newlyDiscoveredEndpoints(now, before))
        assertEquals(emptyMap<String, Set<String>>(), newlyDiscoveredEndpoints(now, now))
    }

    /** Audit C-05: the phone's fallback grace outlasts the Mac's whole backoff step, as on the Mac. */
    @Test fun `the fallback grace outlasts the normal dialer`() {
        assertEquals(35_000L, PEER_DIALS_FALLBACK_GRACE_MILLIS)
        assertTrue(PEER_DIALS_FALLBACK_GRACE_MILLIS > reconnectDelayMillis(Int.MAX_VALUE))
    }

    @Test fun `a peer is armed once until its timer fires, then again`() {
        val timers = mutableListOf<Pair<Long, () -> Unit>>()
        val fallback = PeerDialsFallback { delay, work -> timers += delay to work }
        val fired = mutableListOf<String>()
        assertEquals(listOf("a", "b"), fallback.arm(setOf("b", "a")) { fired += it })
        assertEquals(emptyList<String>(), fallback.arm(setOf("a")) { fired += it }) // a repeated discovery pass
        assertEquals(2, timers.size)
        assertTrue(timers.all { it.first == PEER_DIALS_FALLBACK_GRACE_MILLIS })
        assertTrue(fallback.isPending("a"))
        timers[0].second()
        assertEquals(listOf("a"), fired)
        assertFalse(fallback.isPending("a"))
        assertEquals(listOf("a"), fallback.arm(setOf("a")) { fired += it }) // armed again after it fired
    }

    /** The coordinator waits only for peers the planner leaves to the other side (reasons: ReconnectDiagnosticsTest). */
    @Test fun `the coordinator arms the fallback from its discovery pass`() {
        val source = AppSources.file("PairingCoordinator.kt").readText()
        assertTrue(source.contains("armPeerDialsFallback()\n        }\n    }"))
        assertTrue(source.contains("""filter { peerSkipReason(it) == "peer_dials" && it !in pausedDeviceIds }"""))
        assertTrue(source.contains("""if (reason != "peer_dials" || presence == null || presence.endpoints.isEmpty())"""))
    }

    @Test fun `the backoff doubles and stops at thirty seconds`() {
        assertEquals(listOf(1_000L, 2_000L, 4_000L, 8_000L, 16_000L, 30_000L, 30_000L), (0..6).map(::reconnectDelayMillis))
        assertEquals(1_000L, reconnectDelayMillis(-5))
        assertEquals(30_000L, reconnectDelayMillis(Int.MAX_VALUE))
    }

    @Test fun `a peer with heartbeats expires after thirty seconds`() {
        assertFalse(heartbeatExpired(true, lastReceivedAtMillis = 0, nowMillis = 29_999))
        assertTrue(heartbeatExpired(true, lastReceivedAtMillis = 0, nowMillis = 30_000))
    }

    @Test fun `a peer without them gets ninety seconds, not forever`() {
        assertFalse(heartbeatExpired(false, lastReceivedAtMillis = 0, nowMillis = 89_999))
        assertTrue(heartbeatExpired(false, lastReceivedAtMillis = 0, nowMillis = 90_000))
        assertTrue(heartbeatExpired(false, lastReceivedAtMillis = 0, nowMillis = Long.MAX_VALUE))
    }

    @Test fun `a new session is not expired at once`() {
        val now = 1_000_000L
        assertFalse(heartbeatExpired(true, now, now))
        assertFalse(heartbeatExpired(false, now, now))
    }

    /**
     * Audit 2026-12-26 C-03 / C-04 (source pin; the limits themselves are LimiterTest): every accepted socket is admitted before TLS, its ticket is
     * released at the attempt's end or registration, every attempt (dialled or accepted) has the deadline, and an accept error pauses the loop.
     */
    @Test fun `the listener admits before TLS and every attempt has the deadline`() {
        val source = AppSources.file("TlsControlTransport.kt").readText()
        assertTrue(source.contains("val ticket = admit(socket) ?: continue"))
        assertTrue(source.contains("admission::admit"))
        assertEquals(2, Regex("""tickets\.remove\(""").findAll(source).count() - 1) // registered + attempt ended (+ the race guard in run)
        assertTrue(source.contains("}, ATTEMPT_DEADLINE_MILLIS, TimeUnit.MILLISECONDS)"))
        assertTrue(source.contains("Thread.sleep(ACCEPT_ERROR_PAUSE_MILLIS)"))
        assertFalse(source.contains(".getOrNull() ?: continue"))
    }

    /** Audit 2026-12-26 C-02: a read loop stuck in a write (its session's lock held for good) cannot keep a dead session alive. */
    @Test fun `the heartbeat watchdog expires a session whose writer is stuck, exactly once`() {
        val sessionLock = Any()
        val writerStuck = java.util.concurrent.CountDownLatch(1)
        val writer = Thread {
            synchronized(sessionLock) { writerStuck.countDown(); Thread.sleep(Long.MAX_VALUE) } // a TLS write on a dead link
        }.apply { isDaemon = true; start() }
        writerStuck.await()
        val start = System.nanoTime()
        var ended = 0
        kotlinx.coroutines.runBlocking {
            kotlinx.coroutines.withTimeout(5_000) {
                watchSessionLiveness(
                    intervalMillis = 10,
                    alive = { ended == 0 },
                    expired = { System.nanoTime() - start >= 50_000_000L },
                    confirmMillis = 10,
                ) { ended++ }
            }
        }
        assertEquals(1, ended)
        assertTrue(writer.isAlive)
    }

    /** QA R2: an expiry seen right after the CPU resumes, gone a moment later (the reader delivered what arrived), ends nothing. */
    @Test fun `the heartbeat watchdog ends a session only when the expiry still holds a moment later`() {
        var ended = false
        var checks = 0
        kotlinx.coroutines.runBlocking {
            kotlinx.coroutines.withTimeout(5_000) {
                // Expired at the first check only, then fresh data; the session goes away after a few rounds.
                watchSessionLiveness(intervalMillis = 5, alive = { checks < 6 }, expired = { ++checks == 1 }, confirmMillis = 5) { ended = true }
            }
        }
        assertFalse(ended)
    }

    @Test fun `the heartbeat watchdog stops with its session and never ends it then`() {
        var ended = false
        var checks = 0
        kotlinx.coroutines.runBlocking {
            kotlinx.coroutines.withTimeout(5_000) {
                watchSessionLiveness(intervalMillis = 5, alive = { ++checks < 3 }, expired = { false }) { ended = true }
            }
        }
        assertFalse(ended)
        assertEquals(3, checks)
    }

    @Test fun `network loss acts at once the first time and then only after the debounce`() {
        assertTrue(shouldActOnNetworkLoss(lastHandledElapsedMs = 0, nowMillis = 500_000))
        assertFalse(shouldActOnNetworkLoss(lastHandledElapsedMs = 100_000, nowMillis = 102_999))
        assertTrue(shouldActOnNetworkLoss(lastHandledElapsedMs = 100_000, nowMillis = 103_000))
    }

    @Test fun `connecting works against a listening server`() {
        ServerSocket(0).use { server ->
            connectWithTimeout("127.0.0.1", server.localPort, timeoutMillis = 2_000).use { assertTrue(it.isConnected) }
        }
    }

    @Test fun `connecting to nothing throws`() {
        val unused = ServerSocket(0).use { it.localPort }
        assertThrows(IOException::class.java) { connectWithTimeout("127.0.0.1", unused, timeoutMillis = 2_000) }
    }
}
