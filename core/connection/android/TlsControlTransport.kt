package dev.telun.android

import dev.telun.core.tlsauth.AdmissionDecision
import dev.telun.core.tlsauth.AdmissionTicket
import dev.telun.core.tlsauth.AuthOutcome
import dev.telun.core.tlsauth.HandshakeHandle
import dev.telun.core.tlsauth.KnownSources
import dev.telun.core.tlsauth.ListenerAdmission
import dev.telun.core.tlsauth.RemoteAddress
import dev.telun.core.tlsauth.SigningBudget
import dev.telun.core.tlsauth.TlsAuthEnvironment
import dev.telun.core.tlsauth.TlsAuthLimits
import dev.telun.core.tlsauth.TlsAuthenticator
import dev.telun.core.tlstransport.AndroidPlatformTls
import dev.telun.core.tlstransport.ExecutorTimerPort
import dev.telun.core.tlstransport.FactsResult
import dev.telun.core.tlstransport.SslFacts
import dev.telun.core.tlstransport.SslSocketByteStream
import dev.telun.core.tlstransport.SystemMonotonicClock
import dev.telun.core.tlstransport.TlsContextFactory
import dev.telun.core.tlstransport.TlsLeafIdentity
import dev.telun.core.tlstransport.TlsLeafIdentityFactory
import java.io.InputStream
import java.net.SocketTimeoutException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLSocket

/**
 * TLS STEP 3 (plan/tls-clean-roadmap.md): the control connection over TLS 1.3, as on the Mac (TlsControlTransport.swift). One listener and the dialer:
 * TLS with a throw-away in-memory leaf (the platform accepts any certificate), the ALPN protocol `telun/1` REQUIRED after the handshake (Conscrypt as
 * the acceptor completes a handshake without a protocol when nothing matches), then `tls.auth` proves the device identity and TlsConnectionRegistry
 * registers the session under the trust lock. Nothing here decides trust.
 *
 * The only transport to a Mac since TLS step 5, on 42458 (the port V1 used; the provisional 42459 is gone with V1).
 * Threading: one accept thread, one thread per handshake (blocking SSLSocket), timers on [timerExecutor]; the registry is thread-safe.
 */
internal class TlsControlTransport(
    private val localDeviceId: String,
    private val trust: AndroidTrustRegistry,
    private val ledger: RevocationLedger,
    private val identity: TlsIdentityLifecycle,
    private val identityKey: () -> TelunIdentityKey?,
    transactions: TrustTransactions,
) {
    /** An authenticated session, with the TLS socket underneath (remote address only) and the side that dialled. */
    class Adopted(val session: TlsSession, val socket: SSLSocket, val initiatedLocally: Boolean)

    private val clock = SystemMonotonicClock()
    private val limits = TlsAuthLimits()
    private val known = KnownSources(limits, clock)
    private val budget = SigningBudget(limits, clock, known)
    /** Audit C-03: every accepted TCP connection is admitted (pending and rate limits per source) BEFORE any TLS work (interfaces.md, C3). */
    private val admission = ListenerAdmission(limits, clock, known)
    /** The admission ticket of each accepted attempt, released when the attempt ends or registers. */
    private val tickets = ConcurrentHashMap<Long, AdmissionTicket>()
    private val timerExecutor = Executors.newSingleThreadScheduledExecutor { Thread(it, "tls-auth-timers").apply { isDaemon = true } }
    @Volatile private var leaf: TlsLeafIdentity? = null
    @Volatile private var context: SSLContext? = null
    @Volatile private var server: SSLServerSocket? = null
    /** Between start() and stop(); a failed listener is replaced only while running. */
    @Volatile private var running = false
    @Volatile private var listenerRestarts = 0
    private val sockets = ConcurrentHashMap<Long, Pair<SSLSocket, Boolean>>()
    private val handles = ConcurrentHashMap<Long, HandshakeHandle>()
    /** Devices with a dial in flight: at most one per device (hardware 2026-12-13: parallel redials raced each other in the arbitration). */
    private val dialing = ConcurrentHashMap.newKeySet<String>()

    val registry: TlsConnectionRegistry = TlsConnectionRegistry.create(
        TlsConnectionRegistry.Environment(localDeviceId, TlsPinDirectory(trust, ledger), TlsRevocationView(ledger), identity, trust::trustGeneration),
        transactions,
    )

    @Volatile var onAdopted: (Adopted) -> Unit = {}
    @Volatile var onEnded: (TlsSession, TlsEnd) -> Unit = { _, _ -> }
    @Volatile var onAttemptEnded: (expectedPeer: String?, end: TlsAttemptEnd) -> Unit = { _, _ -> }
    @Volatile var record: (event: String, outcome: String, peer: String?, data: Map<String, Any?>) -> Unit = { _, _, _, _ -> }

    private fun emit(event: String, outcome: String, peer: String?, data: Map<String, Any?> = emptyMap()) = record(event, outcome, peer, data)

    /** Where a dial failed and how long it took: categories and numbers only, never the address (diagnostics.md "Not logged"). */
    private fun dialFacts(stage: String, host: String, startedAt: Long, error: Throwable): Map<String, Any?> = mapOf(
        "stage" to stage,
        "family" to hostFamily(host),
        "durationMs" to (System.nanoTime() - startedAt) / 1_000_000,
        "timeout" to (error is java.net.SocketTimeoutException),
    )

    private fun hostFamily(host: String): String = when {
        host.contains('%') || host.startsWith("fe80", ignoreCase = true) -> "ipv6_link_local"
        host.contains(':') -> "ipv6"
        host.matches(Regex("""\d{1,3}(\.\d{1,3}){3}""")) -> "ipv4"
        else -> "hostname"
    }

    init {
        registry.sink = object : TlsSessionSink {
            override fun sessionRegistered(session: TlsSession) {
                dialing.remove(slot(session.peerDeviceId))
                tickets.remove(session.id.value)?.release()
                val entry = sockets[session.id.value] ?: return session.close()
                handles.remove(session.id.value)
                onAdopted(Adopted(session, entry.first, entry.second))
            }
            override fun sessionEnded(session: TlsSession, reason: TlsEnd) {
                sockets.remove(session.id.value)?.let { it.first.closeInBackground() }
                onEnded(session, reason)
            }
            override fun attemptEnded(id: TlsAttemptId, expectedPeer: String?, end: TlsAttemptEnd) {
                sockets.remove(id.value)?.let { it.first.closeInBackground() }
                handles.remove(id.value)
                tickets.remove(id.value)?.release()
                expectedPeer?.let { dialing.remove(slot(it)) }
                onAttemptEnded(expectedPeer, end)
            }
        }
    }

    // region lifecycle

    fun start() {
        running = true
        if (server != null) return
        val context = sslContext() ?: return
        val listener = runCatching { context.serverSocketFactory.createServerSocket(PORT) as SSLServerSocket }.getOrElse {
            emit("listener_down", it.javaClass.simpleName, null)
            return scheduleListenerRestart()
        }
        server = listener
        listenerRestarts = 0
        emit("listener_started", "ok", null)
        Thread({
            while (!listener.isClosed) {
                val socket = runCatching { listener.accept() as SSLSocket }.getOrElse {
                    // A persistent accept error (no file descriptors left) must not spin the CPU (audit C-03).
                    if (!listener.isClosed) runCatching { Thread.sleep(ACCEPT_ERROR_PAUSE_MILLIS) }
                    null
                } ?: continue
                val ticket = admit(socket) ?: continue
                Thread({ run(socket, initiatedLocally = false, expectedPeer = null, ticket = ticket) }, "tls-accept").apply { isDaemon = true; start() }
            }
            // Closed by something else than stop() (the system, a network change): replaced like a failed start.
            if (running && server === listener) {
                server = null
                emit("listener_down", "closed", null)
                scheduleListenerRestart()
            }
        }, "tls-listener").apply { isDaemon = true; start() }
    }

    /**
     * Parity with the Mac's C-10: a listener that could not be opened or that closed by itself is opened again after the
     * reconnect backoff (1, 2, 4 … 30 s) for as long as the transport runs. Without it the phone accepted no connection until
     * the app restarted, and the Mac (the lower id, which dials) could not reach it.
     */
    private fun scheduleListenerRestart() {
        val delay = reconnectDelayMillis(listenerRestarts++)
        runCatching { timerExecutor.schedule({ if (running && server == null) start() }, delay, TimeUnit.MILLISECONDS) }
    }

    fun stop() {
        running = false
        runCatching { server?.close() }
        server = null
        registry.abortAll()
    }

    /** One dial to [deviceId] at [host], on its own thread. Results arrive through [onAdopted] or [onAttemptEnded]. */
    fun dial(host: String, deviceId: String) {
        val context = sslContext() ?: return
        if (!dialing.add(slot(deviceId))) return emit("dial_skipped", "in_flight", deviceId)
        Thread({
            val startedAt = System.nanoTime()
            // Bounded like the V1 dial (hardware 2026-12-13: on mobile data an unbounded connect held the per-device dial for ~40 s).
            val socket = runCatching {
                (context.socketFactory.createSocket() as SSLSocket).also { candidate ->
                    runCatching { candidate.connect(java.net.InetSocketAddress(host, PORT), CONNECT_TIMEOUT_MILLIS) }.onFailure { candidate.closeQuietly(); throw it }
                }
            }.getOrElse {
                emit("dial_failed", it.javaClass.simpleName, deviceId, dialFacts("tcp", host, startedAt, it))
                dialing.remove(slot(deviceId))
                onAttemptEnded(deviceId, TlsAttemptEnd.of(TlsEnd.TRANSPORT_FAILED))
                return@Thread
            }
            run(socket, initiatedLocally = true, expectedPeer = deviceId)
        }, "tls-dial").apply { isDaemon = true; start() }
    }

    // endregion

    // region one connection: TLS, ALPN check, tls.auth, registration

    /** The admission of one accepted TCP connection (audit C-03); null when it was refused and closed. */
    private fun admit(socket: SSLSocket): AdmissionTicket? {
        val address = socket.inetAddress?.address?.let { runCatching { RemoteAddress.of(it) }.getOrNull() }
        val refusal = when (val decision = address?.let(admission::admit)) {
            is AdmissionDecision.Admit -> return decision.ticket
            is AdmissionDecision.Refuse -> decision.reason.name.lowercase()
            null -> "no_address"
        }
        socket.closeQuietly()
        // A flood is recorded, not each connection of it (at most one entry per window).
        val now = System.nanoTime()
        val last = lastRefusalRecordedAt.get()
        if (now - last >= REFUSAL_RECORD_WINDOW_NANOS && lastRefusalRecordedAt.compareAndSet(last, now)) emit("admission_refused", refusal, null)
        return null
    }

    private val lastRefusalRecordedAt = java.util.concurrent.atomic.AtomicLong(System.nanoTime() - REFUSAL_RECORD_WINDOW_NANOS)

    /**
     * Audit C-21: one connection, whatever it throws. An exception used to escape the dial or accept thread (and crash the
     * process) or, without a crash, leave the device "in flight" for good, so it was never dialled again. An attempt that began
     * is failed in the registry (its end frees the slot and the ticket and closes the socket); one that did not is cleaned here.
     */
    private fun run(socket: SSLSocket, initiatedLocally: Boolean, expectedPeer: String?, ticket: AdmissionTicket? = null) {
        try {
            runAttempt(socket, initiatedLocally, expectedPeer, ticket)
        } catch (failure: Throwable) {
            emit("attempt_failed", failure.javaClass.simpleName, expectedPeer)
            val id = sockets.entries.firstOrNull { it.value.first === socket }?.key
            if (id != null) {
                registry.attemptFailed(TlsAttemptId(id), TlsEnd.TRANSPORT_FAILED)
            } else {
                ticket?.release()
                expectedPeer?.let { dialing.remove(slot(it)) }
                socket.closeQuietly()
            }
        }
    }

    /** Audit C-21: the dial slot of a device by its canonical id (lowercase UUID), so adding and removing agree whatever the casing. */
    private fun slot(deviceId: String): String = runCatching { java.util.UUID.fromString(deviceId).toString() }.getOrDefault(deviceId.lowercase())

    private fun runAttempt(socket: SSLSocket, initiatedLocally: Boolean, expectedPeer: String?, ticket: AdmissionTicket?) {
        val leaf = leaf ?: run { ticket?.release(); expectedPeer?.let { dialing.remove(slot(it)) }; return socket.closeQuietly() }
        val active = identity.authorization() as? TlsIdentityAuthorization.Active
        val key = identityKey()
        val signer = key?.let { TlsIdentitySigner.create(identity, it) }
        if (active == null || signer == null) {
            emit("attempt_refused", "identity_not_active", expectedPeer)
            ticket?.release()
            expectedPeer?.let { dialing.remove(slot(it)) }
            return socket.closeQuietly()
        }
        val environment = TlsAuthEnvironment(localDeviceId, active.key, TlsPinDirectory(trust, ledger), TlsRevocationView(ledger), budget, limits, clock)
        var stream: SslSocketByteStream? = null
        var attempt: Long? = null
        // null: end the handshake; a device id: that device was revoked while the handshake runs.
        val id = registry.beginAttempt(initiatedLocally, expectedPeer, environment) { revoked ->
            val handle = attempt?.let { handles[it] }
            if (revoked != null && handle != null) handle.revocationChanged(revoked) else { stream?.close(); socket.closeQuietly() }
        } ?: run { ticket?.release(); expectedPeer?.let { dialing.remove(slot(it)) }; return socket.closeQuietly() }
        attempt = id.value
        sockets[id.value] = socket to initiatedLocally
        if (ticket != null) {
            tickets[id.value] = ticket
            // Ended in between (an abort on another thread): its end found no ticket to release. null: already out of the
            // registry's bounded history, ended too (review L-3).
            if (registry.state(id).let { it == null || it is TlsAttemptState.Closed || it is TlsAttemptState.Rejected }) tickets.remove(id.value)?.release()
        }
        // Audit C-03 / C-04: no attempt, dialled or accepted, stays unauthenticated for longer than the deadline. A per-read
        // socket timeout does not bound a handshake that trickles one byte at a time, and a dial would hold the device's slot.
        timerExecutor.schedule({
            val state = registry.state(id)
            if (state == TlsAttemptState.Connecting || state == TlsAttemptState.Authenticating) {
                emit(if (initiatedLocally) "dial_deadline" else "accept_deadline", if (state == TlsAttemptState.Connecting) "connecting" else "authenticating", expectedPeer)
                // Its end closes the socket (the sink), which ends a blocked handshake. Not on the timer thread: every tls.auth
                // timer shares it, and a close that waits on the stuck handshake must not stall them (review U-1).
                Thread({ registry.attemptFailed(id, TlsEnd.TRANSPORT_FAILED) }, "tls-deadline").apply { isDaemon = true; start() }
            }
        }, ATTEMPT_DEADLINE_MILLIS, TimeUnit.MILLISECONDS)
        try {
            TlsContextFactory.configure(socket, server = !initiatedLocally, platform = AndroidPlatformTls)
            socket.sslParameters = socket.sslParameters.apply { applicationProtocols = arrayOf(ALPN) }
            socket.soTimeout = HANDSHAKE_TIMEOUT_MILLIS
            socket.startHandshake()
            socket.soTimeout = 0
        } catch (e: Exception) {
            registry.attemptFailed(id, TlsEnd.TRANSPORT_FAILED)
            return socket.closeQuietly()
        }
        // ALPN is not enforcement: require ours, else close before any byte.
        if (socket.applicationProtocol != ALPN) {
            emit("alpn_refused", socket.applicationProtocol?.ifEmpty { "none" } ?: "none", expectedPeer)
            registry.attemptFailed(id, TlsEnd.AUTHENTICATION_FAILED)
            return socket.closeQuietly()
        }
        val facts = (SslFacts.extract(socket, leaf.publicKey, AndroidPlatformTls) as? FactsResult.Ok)?.facts ?: run {
            registry.attemptFailed(id, TlsEnd.AUTHENTICATION_FAILED)
            return socket.closeQuietly()
        }
        if (!registry.markAuthenticating(id)) return socket.closeQuietly()
        val byteStream = SslSocketByteStream(socket).also { stream = it }
        val authenticator = TlsAuthenticator(environment, signer, ExecutorTimerPort(timerExecutor))
        val completion: (AuthOutcome) -> Unit = registry.completionFor(id)
        handles[id.value] = if (expectedPeer != null) {
            authenticator.authenticateAsDialer(byteStream, facts, expectedPeer, completion)
        } else {
            authenticator.authenticateAsAcceptor(byteStream, facts, completion)
        }
    }

    /** An open pair-v1 connection to a Mac: the TLS socket and what both ends compute from it (pairing-tls.md §2). */
    class PairingConnection(val socket: SSLSocket, val exporter: ByteArray, val ownLeaf: ByteArray, val peerLeaf: ByteArray)

    /**
     * TLS STEP 4: dials [host] for QR pairing (ALPN telun-pair/1, required after the handshake), blocking; null when it cannot connect or the
     * Mac does not speak pair-v1. Never registered: a pairing connection is not a session.
     */
    fun dialPairing(host: String): PairingConnection? {
        val context = sslContext() ?: return null
        val leaf = leaf ?: return null
        val socket = runCatching { context.socketFactory.createSocket() as SSLSocket }.getOrNull() ?: return null
        val startedAt = System.nanoTime()
        var stage = "tcp"
        return runCatching {
            socket.connect(java.net.InetSocketAddress(host, PORT), CONNECT_TIMEOUT_MILLIS)
            stage = "tls"
            TlsContextFactory.configure(socket, server = false, platform = AndroidPlatformTls)
            socket.sslParameters = socket.sslParameters.apply { applicationProtocols = arrayOf(PairTls.ALPN) }
            socket.soTimeout = HANDSHAKE_TIMEOUT_MILLIS
            socket.startHandshake()
            stage = "alpn"
            check(socket.applicationProtocol == PairTls.ALPN) { "no pair-v1" }
            stage = "facts"
            val facts = (SslFacts.extract(socket, leaf.publicKey, AndroidPlatformTls, PairTls.EXPORTER_LABEL) as? FactsResult.Ok)?.facts ?: error("facts")
            PairingConnection(socket, facts.exporter, leaf.publicKey, facts.peerLeafPublicKey)
        }.getOrElse {
            emit("pairing_dial_failed", it.javaClass.simpleName, null, dialFacts(stage, host, startedAt, it))
            socket.closeQuietly()
            null
        }
    }

    /** The throw-away leaf of this run and its context (rotation is a later step); null when the platform could not make one. */
    @Synchronized private fun sslContext(): SSLContext? {
        context?.let { return it }
        val made = runCatching { TlsLeafIdentityFactory.create() }.getOrElse {
            emit("leaf_failed", it.javaClass.simpleName, null)
            return null
        }
        leaf = made
        return TlsContextFactory.create(made).also { context = it }
    }

    private fun SSLSocket.closeQuietly() { runCatching { close() } }

    /** The registry's end of an attempt or session closes its socket without waiting (QA R1: a close may wait for a stuck write). */
    private fun SSLSocket.closeInBackground() { Thread({ closeQuietly() }, "tls-close").apply { isDaemon = true; start() } }

    // endregion

    companion object {
        const val PORT = 42_458
        const val ALPN = "telun/1"
        private const val HANDSHAKE_TIMEOUT_MILLIS = 10_000
        /** As the Mac's `dialDeadline`, counted from the TCP connection (the connect has its own 5 s). */
        internal const val ATTEMPT_DEADLINE_MILLIS = 15_000L
        private const val ACCEPT_ERROR_PAUSE_MILLIS = 1_000L
        private const val REFUSAL_RECORD_WINDOW_NANOS = 10_000_000_000L
    }
}

/**
 * TLS STEP 3: the bytes a TLS session pushes, as the blocking stream the session read loop expects. A read waits at most [timeoutMillis] and then throws
 * SocketTimeoutException (the loop's heartbeat tick, as the V1 socket's soTimeout); after [finish] every read ends the stream (-1).
 */
internal class TlsLineInput(private val timeoutMillis: Long) : InputStream() {
    private val queue = LinkedBlockingQueue<ByteArray>()
    @Volatile private var finished = false
    private var chunk: ByteArray? = null
    private var position = 0

    fun offer(bytes: ByteArray) { if (!finished && bytes.isNotEmpty()) queue.offer(bytes) }

    fun finish() {
        finished = true
        queue.offer(END)
    }

    override fun read(): Int {
        val one = ByteArray(1)
        return if (read(one, 0, 1) <= 0) -1 else one[0].toInt() and 0xFF
    }

    override fun read(b: ByteArray, off: Int, len: Int): Int {
        if (len == 0) return 0
        var current = chunk
        if (current == null || position >= current.size) {
            val next = queue.poll(timeoutMillis, TimeUnit.MILLISECONDS) ?: throw SocketTimeoutException("no TLS data")
            if (next === END) { queue.offer(END); return -1 }
            current = next
            chunk = next
            position = 0
        }
        val n = minOf(len, current.size - position)
        System.arraycopy(current, position, b, off, n)
        position += n
        return n
    }

    private companion object { val END = ByteArray(0) }
}
