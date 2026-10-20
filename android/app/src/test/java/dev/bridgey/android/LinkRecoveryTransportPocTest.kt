package dev.bridgey.android

import java.io.BufferedReader
import java.io.InputStreamReader
import java.io.PrintWriter
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import kotlin.concurrent.thread
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * POC-1 over real loopback sockets (test-only harness, not the Bridgey wire protocol): a link
 * driven by LinkRecoveryPolicy goes stale when its peer stops answering on an open socket (what a
 * network change leaves behind), probes, closes it, dials the peer's NEW endpoint (what discovery
 * reports after the change), authenticates and only counts as recovered once traffic flows.
 * Timings are scaled down; the decisions are the production policy's.
 */
class LinkRecoveryTransportPocTest {
    private enum class Mode { RESPONSIVE, SILENT_AFTER_AUTH }

    /** A fake peer: "auth" -> "ok" then "features"; "ping" -> "pong" (unless silent). */
    private class FakePeer(@Volatile var mode: Mode = Mode.RESPONSIVE) {
        val server = ServerSocket(0, 10, InetAddress.getLoopbackAddress())
        val port get() = server.localPort
        private val clients = mutableListOf<Socket>()
        @Volatile var silent = false

        init {
            thread(isDaemon = true) {
                while (!server.isClosed) {
                    val socket = runCatching { server.accept() }.getOrNull() ?: break
                    synchronized(clients) { clients += socket }
                    thread(isDaemon = true) { serve(socket) }
                }
            }
        }

        private fun serve(socket: Socket) = runCatching {
            val input = BufferedReader(InputStreamReader(socket.getInputStream()))
            val output = PrintWriter(socket.getOutputStream(), true)
            while (true) {
                val line = input.readLine() ?: break
                if (silent) continue // open socket, no communication
                when (line) {
                    "auth" -> {
                        output.println("ok")
                        if (mode == Mode.SILENT_AFTER_AUTH) silent = true else output.println("features")
                    }
                    "ping" -> output.println("pong")
                }
            }
        }

        fun close() {
            runCatching { server.close() }
            synchronized(clients) { clients.forEach { runCatching { it.close() } } }
        }
    }

    /** The link under test: executes the policy's actions against real sockets. */
    private class Link(private val policy: LinkRecoveryPolicy, private val endpoint: () -> Int?) {
        @Volatile private var socket: Socket? = null
        @Volatile private var phase = LinkPhase.NONE
        @Volatile private var lastReceivedAt = 0L
        @Volatile private var probeSentAt: Long? = null
        @Volatile private var trafficSinceConnected = false
        @Volatile private var recovering = false
        private var failedAttempts = 0
        private var lastAttemptAt: Long? = null
        val actions = mutableListOf<RecoveryAction>()
        val dialResults = mutableListOf<LinkReason?>()

        fun tick(): LinkDecision {
            val now = System.currentTimeMillis()
            val decision = policy.decide(
                LinkObservation(
                    phase = phase,
                    lastReceivedAgeMs = if (phase == LinkPhase.AUTHENTICATED) now - lastReceivedAt else null,
                    probeOutstandingMs = probeSentAt?.let { now - it },
                    trafficSinceConnected = trafficSinceConnected,
                    recovering = recovering,
                    endpointKnown = endpoint() != null,
                    failedAttempts = failedAttempts,
                    msSinceLastAttempt = lastAttemptAt?.let { now - it },
                ),
            )
            if (decision.action != RecoveryAction.NONE) actions += decision.action
            when (decision.action) {
                RecoveryAction.PROBE -> { probeSentAt = now; send("ping") }
                RecoveryAction.CLOSE_STALE_SESSION -> { recovering = true; close() }
                RecoveryAction.DIAL -> dial(endpoint()!!)
                else -> Unit
            }
            return decision
        }

        fun connect() = dial(endpoint()!!)

        private fun dial(port: Int) {
            lastAttemptAt = System.currentTimeMillis()
            val connected = runCatching { connectWithTimeout(InetAddress.getLoopbackAddress().hostAddress!!, port, 1_000) }
            dialResults += connected.exceptionOrNull()?.let(::classifyConnectFailure)
            val newSocket = connected.getOrElse { failedAttempts++; return }
            socket = newSocket
            phase = LinkPhase.CONNECTING
            trafficSinceConnected = false
            probeSentAt = null
            thread(isDaemon = true) { read(newSocket) }
            send("auth")
        }

        private fun read(current: Socket) = runCatching {
            val input = BufferedReader(InputStreamReader(current.getInputStream()))
            while (true) {
                val line = input.readLine() ?: break
                if (socket !== current) break
                lastReceivedAt = System.currentTimeMillis()
                probeSentAt = null
                if (line == "ok") {
                    // Authenticated (TCP + handshake), but not yet proven to carry traffic.
                    phase = LinkPhase.AUTHENTICATED
                    failedAttempts = 0
                } else if (phase == LinkPhase.AUTHENTICATED) {
                    trafficSinceConnected = true
                }
            }
        }.also { if (socket === current) { phase = LinkPhase.NONE } }

        private fun send(line: String) {
            runCatching { PrintWriter(socket!!.getOutputStream(), true).println(line) }
        }

        fun close() {
            runCatching { socket?.close() }
            socket = null
            phase = LinkPhase.NONE
        }
    }

    private val policy = LinkRecoveryPolicy(
        suspectAfterMs = 150, probeTimeoutMs = 150, deadAfterMs = 1_000, maxAttempts = 3, backoffMs = { 50 },
    )
    private val peers = mutableListOf<FakePeer>()
    private fun peer(mode: Mode = Mode.RESPONSIVE) = FakePeer(mode).also { peers += it }

    @After fun tearDown() = peers.forEach { it.close() }

    private fun Link.runUntil(timeoutMs: Long, done: (LinkDecision) -> Boolean): LinkDecision {
        val deadline = System.currentTimeMillis() + timeoutMs
        var last = tick()
        while (!done(last) && System.currentTimeMillis() < deadline) {
            Thread.sleep(25)
            last = tick()
        }
        return last
    }

    @Test fun aStaleSessionIsDetectedClosedAndRecoveredOnTheNewEndpoint() {
        val before = peer()
        val after = peer()
        var currentEndpoint: Int? = before.port
        val link = Link(policy) { currentEndpoint }
        link.connect()
        // Healthy only once traffic flows after authentication (the peer's "features" after "ok").
        assertEquals(LinkHealth.HEALTHY, link.runUntil(2_000) { it.health == LinkHealth.HEALTHY }.health)
        assertFalse(RecoveryAction.CLOSE_STALE_SESSION in link.actions)

        // Network change: the old socket stays open but carries nothing; discovery reports a new endpoint.
        before.silent = true
        currentEndpoint = after.port

        val verified = link.runUntil(5_000) { it.health == LinkHealth.RECOVERED_VERIFIED }
        assertEquals(LinkHealth.RECOVERED_VERIFIED, verified.health)
        val order = link.actions.dropWhile { it != RecoveryAction.PROBE }
        assertEquals(listOf(RecoveryAction.PROBE, RecoveryAction.CLOSE_STALE_SESSION, RecoveryAction.DIAL), order.distinct().take(3))
        assertEquals(1, link.actions.count { it == RecoveryAction.DIAL })
    }

    @Test fun anAuthenticatedButSilentNewSessionIsNotCountedAsRecovered() {
        val target = peer(Mode.SILENT_AFTER_AUTH)
        val link = Link(policy) { target.port }
        link.connect()
        val first = link.runUntil(500) { it.health == LinkHealth.RECOVERING }
        assertEquals(LinkHealth.RECOVERING, first.health)
        // It never becomes HEALTHY / RECOVERED_VERIFIED; it is closed as dead at the timeout.
        val end = link.runUntil(3_000) { it.action == RecoveryAction.CLOSE_STALE_SESSION }
        assertEquals(RecoveryAction.CLOSE_STALE_SESSION, end.action)
        assertTrue(link.actions.none { it == RecoveryAction.PROBE })
    }

    @Test fun aDiscoveredPeerThatRefusesTcpIsRetriedWithinTheBudgetThenGivenUp() {
        val closed = peer().also { it.close() } // discovery still lists it; TCP refuses
        val link = Link(policy) { closed.port }
        val end = link.runUntil(5_000) { it.action == RecoveryAction.GIVE_UP }
        assertEquals(RecoveryAction.GIVE_UP, end.action)
        assertEquals(3, link.actions.count { it == RecoveryAction.DIAL })
        assertTrue(link.dialResults.all { it == LinkReason.CONNECTION_REFUSED })
        // Giving up is stable: more ticks do not dial again.
        repeat(5) { link.tick() }
        assertEquals(3, link.actions.count { it == RecoveryAction.DIAL })
    }

    @Test fun aHealthySessionIsNeverRestarted() {
        val target = peer()
        val link = Link(policy) { target.port }
        link.connect()
        val deadline = System.currentTimeMillis() + 1_500
        while (System.currentTimeMillis() < deadline) { link.tick(); Thread.sleep(25) }
        assertFalse(RecoveryAction.CLOSE_STALE_SESSION in link.actions)
        assertFalse(RecoveryAction.DIAL in link.actions)
        assertTrue("quiet periods are probed, not torn down", RecoveryAction.PROBE in link.actions)
    }
}
