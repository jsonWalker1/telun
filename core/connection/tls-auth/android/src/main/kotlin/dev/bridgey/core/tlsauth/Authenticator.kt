package dev.bridgey.core.tlsauth

// interfaces.md sections 2.1 and 4.5. The driver connects a pure machine to a byte stream, a signer and timers, and is the ONLY place
// that produces a SecureChannel. SecureChannel is a sealed interface: another module cannot implement it, and its only implementation is private to this file.

sealed interface AuthOutcome {
    class Authenticated(val channel: SecureChannel) : AuthOutcome
    class Failed(val failure: TlsAuthFailure) : AuthOutcome
    /** The acceptor refused without a reply (the stream is closed at the deadline from accept, so refusals look alike). */
    class ClosedSilently(val reason: LocalReason) : AuthOutcome
}

/** Lets the owner of a handshake abort it, e.g. when a Forget completes while it is in progress. */
class HandshakeHandle internal constructor() {
    internal var feed: ((MachineEvent) -> Unit)? = null
    fun revocationChanged(deviceId: String) { feed?.invoke(MachineEvent.RevocationChanged(deviceId)) }
}

/**
 * An authenticated channel. Its I/O is not usable directly by the application: it must be CLAIMED once ([claim]), and only the claimant gets [ClaimedChannel]'s operations. So a
 * consumer that obtained the raw outcome and the registry cannot both drive the channel: whoever claims first owns it, and a second claim returns null (the registry then refuses
 * to register: fail closed). Both interfaces are sealed: only this file can implement them.
 *
 * DELIVERY GUARANTEES (one lock, no callback under it): every accepted chunk is delivered to the receiver EXACTLY ONCE and IN ORDER; chunks that arrive before a receiver is
 * installed are queued (bound: [PENDING_CHUNK_LIMIT] chunks and [PENDING_BYTE_LIMIT] bytes) and delivered when it is; installing a receiver, an incoming chunk and a re-entrant
 * callback can race freely, because delivery is a pump that one thread runs at a time and that re-checks the queue before it stops. Installing another receiver replaces the first
 * for every chunk not yet popped. When the bound is exceeded the channel is CLOSED (never silently dropped), the queue is discarded and the close handler fires. After the stream
 * closed no new chunk is accepted; chunks accepted before stay deliverable to a receiver installed later. The close handler fires exactly once, independent of the receiver.
 */
sealed interface SecureChannel {
    val peerDeviceId: String
    val peerIdentityKey: ByteArray
    /** See [AuthenticatedPeer.connectionId]. */
    val connectionId: ByteArray
    /** The one-shot capability to use this channel. null when it was already claimed. */
    fun claim(): ClaimedChannel?
}

const val PENDING_CHUNK_LIMIT = 256
const val PENDING_BYTE_LIMIT = 4 * 1024 * 1024

/** The claimed use of an authenticated channel (see [SecureChannel]). */
sealed interface ClaimedChannel {
    val peerDeviceId: String
    val peerIdentityKey: ByteArray
    val connectionId: ByteArray
    /** The first call receives the bytes that followed `ok` in the same read, then every later chunk. */
    fun setReceiver(handler: (ByteArray) -> Unit)
    /** The handler is called exactly once: when the stream closes, or at once if it already has. It is never called under this channel's lock. */
    fun onClosed(handler: () -> Unit)
    fun send(payload: ByteArray)
    fun close()
}

// The same operations for code inside this module (the module's own tests and the application router): the application module cannot see them.
internal fun SecureChannel.setReceiver(handler: (ByteArray) -> Unit) = (this as AuthenticatedChannel).setReceiverInternal(handler)
internal fun SecureChannel.onClosed(handler: () -> Unit) = (this as AuthenticatedChannel).onClosedInternal(handler)
internal fun SecureChannel.send(payload: ByteArray) = (this as AuthenticatedChannel).sendInternal(payload)
internal fun SecureChannel.close() = (this as AuthenticatedChannel).closeInternal()

private class ClaimedImpl(private val channel: AuthenticatedChannel) : ClaimedChannel {
    override val peerDeviceId get() = channel.peerDeviceId
    override val peerIdentityKey get() = channel.peerIdentityKey
    override val connectionId get() = channel.connectionId
    override fun setReceiver(handler: (ByteArray) -> Unit) = channel.setReceiverInternal(handler)
    override fun onClosed(handler: () -> Unit) = channel.onClosedInternal(handler)
    override fun send(payload: ByteArray) = channel.sendInternal(payload)
    override fun close() = channel.closeInternal()
}

private class AuthenticatedChannel(private val stream: ByteStream, peer: AuthenticatedPeer, leftover: ByteArray) : SecureChannel {
    override val peerDeviceId = peer.deviceId
    override val peerIdentityKey = peer.identityKey
    override val connectionId = peer.connectionId
    private val lock = Any()
    private var claimed = false
    private var receiver: ((ByteArray) -> Unit)? = null
    private val queue = ArrayDeque<ByteArray>()
    private var queuedBytes = 0
    private var pumping = false
    private var inputClosed = false
    private var closedHandler: (() -> Unit)? = null
    private var streamClosed = false
    private var closeDelivered = false

    init {
        if (leftover.isNotEmpty()) { queue.addLast(leftover); queuedBytes = leftover.size }
        // No stream callbacks are installed here: the HandshakeSession keeps them and hands every later chunk and the close over IN ORDER (R1: a chunk that raced the
        // authentication is in its mailbox, and swapping callbacks here would strand it).
    }

    override fun claim(): ClaimedChannel? = synchronized(lock) {
        if (claimed) return null
        claimed = true
        ClaimedImpl(this)
    }

    /** Queues a chunk (bounded) without delivering it; false when the channel was closed because the bound was exceeded. The caller pumps afterwards. */
    fun enqueue(bytes: ByteArray): Boolean {
        val accepted = synchronized(lock) {
            if (inputClosed) return true
            if (queue.size >= PENDING_CHUNK_LIMIT || queuedBytes + bytes.size > PENDING_BYTE_LIMIT) {
                inputClosed = true; queue.clear(); queuedBytes = 0                      // overflow: fail closed, never drop silently
                false
            } else { queue.addLast(bytes); queuedBytes += bytes.size; true }
        }
        if (!accepted) { stream.close(); noteStreamClosed() }     // a local close is not reported by the stream: the handler hears about the overflow here
        return accepted
    }

    /** Delivers queued chunks in order, one thread at a time (a throwing receiver closes the channel: see [failDelivery]). A thread that finds a pump running returns: the running one re-checks the queue under the lock before it stops. */
    fun pump() {
        synchronized(lock) { if (pumping) return; pumping = true }
        while (true) {
            var handler: ((ByteArray) -> Unit)? = null
            val next = synchronized(lock) {
                val r = receiver
                if (r == null || queue.isEmpty()) { pumping = false; null } else { handler = r; val n = queue.removeFirst(); queuedBytes -= n.size; n }
            } ?: return
            try { handler!!(next) } catch (t: Throwable) { failDelivery(); return }
        }
    }

    /**
     * A receiver that throws is a defect of the consumer. The block it was given counts as delivered (once); the queue is discarded by an EXPLICIT policy (no partial stream is
     * handed to the next callback), input is closed, `pumping` is released so nothing stays stuck, and the channel is closed: the close handler hears it exactly once. The
     * exception is contained here (it must not unwind into the transport thread, where peer-chosen bytes could otherwise take the process down).
     */
    private fun failDelivery() {
        synchronized(lock) { inputClosed = true; queue.clear(); queuedBytes = 0; pumping = false }
        runCatching { stream.close() }
        noteStreamClosed()
    }

    fun setReceiverInternal(handler: (ByteArray) -> Unit) { synchronized(lock) { receiver = handler }; pump() }

    fun onClosedInternal(handler: () -> Unit) { synchronized(lock) { closedHandler = handler }; deliverClose() }

    fun noteStreamClosed() { synchronized(lock) { streamClosed = true; inputClosed = true }; deliverClose() }

    private fun deliverClose() {
        val handler = synchronized(lock) {
            val h = closedHandler
            if (!streamClosed || closeDelivered || h == null) return
            closeDelivered = true
            h
        }
        try { handler() } catch (t: Throwable) { /* a throwing close handler is a consumer defect; it must not unwind into the transport thread (it ran once: closeDelivered) */ }
    }

    fun sendInternal(payload: ByteArray) = stream.write(payload)
    fun closeInternal() = stream.close()
}

/** The only way to obtain a handler-facing object: an application router exists only for an authenticated channel. */
class ApplicationRouter(channel: SecureChannel) {
    private val handlers = java.util.concurrent.CopyOnWriteArrayList<(ByteArray) -> Unit>()
    /** Inert (it never receives anything) if the channel was already claimed by another consumer. */
    init { channel.claim()?.setReceiver { bytes -> handlers.forEach { it(bytes) } } }
    fun register(handler: (ByteArray) -> Unit) { handlers.add(handler) }
}

private class HandshakeSession<M : TlsAuthMachine>(
    private val machine: M, private val stream: ByteStream, private val signer: IdentitySigner, private val timers: TimerPort,
    private val clock: MonotonicClock, private var completion: ((AuthOutcome) -> Unit)?
) {
    private val acceptedAt = clock.nowSeconds()
    private val handles = ArrayList<TimerHandle>()
    // C2.6 (K1): events arrive from the stream thread, the timer thread and, for a revocation, from whoever runs Forget. They are put in a MAILBOX under `mailbox` and drained by
    // ONE thread at a time (the one that found it idle), so the machine, the timer handles and `finish` are only ever touched by the draining thread, and no callback runs under
    // the mailbox lock.
    private val mailbox = Any()
    private val queue = ArrayDeque<MachineEvent>()
    private var draining = false
    @Volatile private var done = false
    // R1: set by `finish` (on the draining thread) when the outcome is Authenticated. From then on the mailbox hands every Bytes and the PeerClosed to the channel, in order.
    private var channel: AuthenticatedChannel? = null

    fun start(facts: TlsFacts) {
        // Strong captures on purpose: the session must live until it finishes even if the caller drops the handle.
        // finish() breaks the cycle (it clears these callbacks unless a SecureChannel took the stream over).
        stream.onBytes = { feed(MachineEvent.Bytes(it)) }
        stream.onClosed = { feed(MachineEvent.PeerClosed) }
        feed(MachineEvent.TlsReady(facts))
    }

    /** Events are processed one at a time even if an action produces another event (the signer answers synchronously). */
    fun feed(event: MachineEvent) {
        var overflow = false
        synchronized(mailbox) {
            // Bound the mailbox: a chunk that finds it full closes the stream instead of growing it (the close reaches the machine, or the channel, as PeerClosed: never a silent drop).
            if (event is MachineEvent.Bytes && queue.size >= PENDING_CHUNK_LIMIT) overflow = true
            else { queue.addLast(event); if (draining) return; draining = true }
        }
        if (overflow) { runCatching { stream.close() }; return }
        var forwarded = false
        try {
            while (true) {
                val next = synchronized(mailbox) { if (queue.isEmpty()) { draining = false; null } else queue.removeFirst() } ?: break
                if (done) { if (forward(next)) forwarded = true } else apply(machine.handle(next))
            }
        } catch (t: Throwable) {
            // R4: a failing write or signer must not leave the attempt hanging: close the stream and complete as a transient failure. An Error is still rethrown.
            runCatching { failClosed() }
            synchronized(mailbox) { draining = false }
            if (t is Error) throw t
        }
        if (forwarded) channel?.pump()
    }

    /** After `done`: hands a late event to the authenticated channel, in mailbox order (queue only; the receiver runs outside the drain). True when it queued bytes. */
    private fun forward(event: MachineEvent): Boolean {
        val c = channel ?: return false
        return when (event) {
            is MachineEvent.Bytes -> { c.enqueue(event.data); true }
            MachineEvent.PeerClosed -> { c.noteStreamClosed(); false }
            else -> false
        }
    }

    private fun failClosed() {
        if (done) return
        stream.close()
        finish(AuthOutcome.Failed(TlsAuthFailure.Transient(TransientReason.NETWORK)))
    }

    private fun apply(actions: List<MachineAction>) {
        for (action in actions) {
            if (done) return
            when (action) {
                is MachineAction.Send -> stream.write(action.bytes)
                is MachineAction.StartTimer -> handles.add(timers.schedule(action.afterSeconds) { feed(MachineEvent.Timer(action.kind)) })
                is MachineAction.RequestSignature -> { val signature = MachineEvent.Signature(signer.sign(action.context, action.interaction)); synchronized(mailbox) { queue.addLast(signature) } }
                is MachineAction.CloseSilently -> {
                    finish(AuthOutcome.ClosedSilently(action.reason))
                    val delay = maxOf(0.0, action.minimumDeadlineSeconds - (clock.nowSeconds() - acceptedAt))
                    timers.schedule(delay) { stream.close() }
                }
                is MachineAction.Close -> { stream.close(); finish(AuthOutcome.Failed(action.failure)) }
                is MachineAction.Authenticated -> finish(AuthOutcome.Authenticated(AuthenticatedChannel(stream, action.peer, action.leftover)))
            }
        }
    }

    private fun finish(outcome: AuthOutcome) {
        if (done) return
        done = true
        handles.forEach { it.cancel() }; handles.clear()
        if (outcome is AuthOutcome.Authenticated) channel = outcome.channel as AuthenticatedChannel else { stream.onBytes = null; stream.onClosed = null }
        val callback = completion; completion = null
        callback?.invoke(outcome)
    }
}

class TlsAuthenticator(private val environment: TlsAuthEnvironment, private val signer: IdentitySigner, private val timers: TimerPort) {
    fun authenticateAsAcceptor(stream: ByteStream, facts: TlsFacts, completion: (AuthOutcome) -> Unit): HandshakeHandle =
        run(AcceptorMachine(environment), stream, facts, completion)

    fun authenticateAsDialer(stream: ByteStream, facts: TlsFacts, intendedAcceptorId: String, completion: (AuthOutcome) -> Unit): HandshakeHandle =
        run(DialerMachine(environment, intendedAcceptorId), stream, facts, completion)

    private fun <M : TlsAuthMachine> run(machine: M, stream: ByteStream, facts: TlsFacts, completion: (AuthOutcome) -> Unit): HandshakeHandle {
        val session = HandshakeSession(machine, stream, signer, timers, environment.clock, completion)
        val handle = HandshakeHandle()
        handle.feed = { event -> session.feed(event) }
        session.start(facts)
        return handle
    }
}
