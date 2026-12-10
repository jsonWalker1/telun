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

sealed interface SecureChannel {
    val peerDeviceId: String
    val peerIdentityKey: ByteArray
    /** The first call receives the bytes that followed `ok` in the same read, then every later chunk. */
    fun setReceiver(handler: (ByteArray) -> Unit)
    fun onClosed(handler: () -> Unit)
    fun send(payload: ByteArray)
    fun close()
}

private class AuthenticatedChannel(private val stream: ByteStream, peer: AuthenticatedPeer, leftover: ByteArray) : SecureChannel {
    override val peerDeviceId = peer.deviceId
    override val peerIdentityKey = peer.identityKey
    private var receiver: ((ByteArray) -> Unit)? = null
    private val pending = ArrayList<ByteArray>()
    private var closedHandler: (() -> Unit)? = null

    init {
        if (leftover.isNotEmpty()) pending.add(leftover)
        stream.onBytes = { bytes -> val r = receiver; if (r != null) r(bytes) else pending.add(bytes) }
        stream.onClosed = { closedHandler?.invoke() }
    }

    override fun setReceiver(handler: (ByteArray) -> Unit) { receiver = handler; val queued = pending.toList(); pending.clear(); queued.forEach(handler) }
    override fun onClosed(handler: () -> Unit) { closedHandler = handler }
    override fun send(payload: ByteArray) = stream.write(payload)
    override fun close() = stream.close()
}

/** The only way to obtain a handler-facing object: an application router exists only for an authenticated channel. */
class ApplicationRouter(channel: SecureChannel) {
    private val handlers = ArrayList<(ByteArray) -> Unit>()
    init { channel.setReceiver { bytes -> handlers.toList().forEach { it(bytes) } } }
    fun register(handler: (ByteArray) -> Unit) { handlers.add(handler) }
}

private class HandshakeSession<M : TlsAuthMachine>(
    private val machine: M, private val stream: ByteStream, private val signer: IdentitySigner, private val timers: TimerPort,
    private val clock: MonotonicClock, private var completion: ((AuthOutcome) -> Unit)?
) {
    private val acceptedAt = clock.nowSeconds()
    private val handles = ArrayList<TimerHandle>()
    private val queue = ArrayDeque<MachineEvent>()
    private var draining = false
    private var done = false

    fun start(facts: TlsFacts) {
        // Strong captures on purpose: the session must live until it finishes even if the caller drops the handle.
        // finish() breaks the cycle (it clears these callbacks unless a SecureChannel took the stream over).
        stream.onBytes = { feed(MachineEvent.Bytes(it)) }
        stream.onClosed = { feed(MachineEvent.PeerClosed) }
        feed(MachineEvent.TlsReady(facts))
    }

    /** Events are processed one at a time even if an action produces another event (the signer answers synchronously). */
    fun feed(event: MachineEvent) {
        queue.addLast(event)
        if (draining) return
        draining = true
        try { while (queue.isNotEmpty() && !done) apply(machine.handle(queue.removeFirst())) } finally { draining = false }
    }

    private fun apply(actions: List<MachineAction>) {
        for (action in actions) {
            if (done) return
            when (action) {
                is MachineAction.Send -> stream.write(action.bytes)
                is MachineAction.StartTimer -> handles.add(timers.schedule(action.afterSeconds) { feed(MachineEvent.Timer(action.kind)) })
                is MachineAction.RequestSignature -> queue.addLast(MachineEvent.Signature(signer.sign(action.context, action.interaction)))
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
        if (outcome !is AuthOutcome.Authenticated) { stream.onBytes = null; stream.onClosed = null }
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
