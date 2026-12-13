package dev.bridgey.core.tlsauth

// interfaces.md section 4.3: the two pure state machines. No I/O: events in, actions out, ports queried synchronously at every decision point.

class TlsFacts(val exporter: ByteArray, val ownLeafPublicKey: ByteArray, val peerLeafPublicKey: ByteArray, val remote: Endpoint) {
    /** Fail closed: a missing, short or all-zero exporter and malformed leaf keys never reach the protocol. */
    internal val isUsable: Boolean get() = exporter.size == 32 && exporter.any { it.toInt() != 0 } && ownLeafPublicKey.size == 65 && peerLeafPublicKey.size == 65
}

class TlsAuthEnvironment(val ownDeviceId: String, val ownIdentityKey: ByteArray, val pins: PinDirectory, val revocations: RevocationView,
                         val budget: SigningBudget, val limits: TlsAuthLimits, val clock: MonotonicClock)

/** SHA-256 of the TLS exporter of THIS connection: both ends of one connection compute the same value, two connections never do (it names the connection; a one-way hash, not key material). */
internal fun connectionIdOf(facts: TlsFacts?): ByteArray = java.security.MessageDigest.getInstance("SHA-256").digest(facts?.exporter ?: ByteArray(0))

class AuthenticatedPeer(val deviceId: String, val identityKey: ByteArray, val connectionId: ByteArray = ByteArray(0)) {
    override fun equals(other: Any?) = other is AuthenticatedPeer && other.deviceId == deviceId && other.identityKey.contentEquals(identityKey)
    override fun hashCode() = deviceId.hashCode() * 31 + identityKey.contentHashCode()
}

internal enum class TimerKind { HELLO_TIMEOUT, HANDSHAKE_TIMEOUT }

/** Why an acceptor closed without a reply. Only for local diagnostics: the peer never learns it. */
enum class LocalReason {
    NOT_READY, MALFORMED, NOT_HELLO, WRONG_ACCEPTOR, UNPINNED_DIALER, REVOKED, UNSUPPORTED_VERSION, BUDGET_EXHAUSTED,
    KEY_REFUSED, BAD_DIALER_SIGNATURE, TIMEOUT, PEER_CLOSED, PROTOCOL_VIOLATION,
    /** The pin or revocation store could not answer: refused (fail closed) but not a fact about the dialer (CR-2). */
    STORE_UNAVAILABLE
}

internal sealed interface MachineEvent {
    class TlsReady(val facts: TlsFacts) : MachineEvent
    class Bytes(val data: ByteArray) : MachineEvent
    class Signature(val outcome: SignOutcome) : MachineEvent
    class Timer(val kind: TimerKind) : MachineEvent
    object PeerClosed : MachineEvent
    class RevocationChanged(val deviceId: String) : MachineEvent
}

internal sealed interface MachineAction {
    class Send(val bytes: ByteArray) : MachineAction
    class RequestSignature(val context: ByteArray, val interaction: SignInteraction) : MachineAction
    class StartTimer(val kind: TimerKind, val afterSeconds: Double) : MachineAction
    class CloseSilently(val reason: LocalReason, val minimumDeadlineSeconds: Double) : MachineAction
    class Close(val failure: TlsAuthFailure) : MachineAction
    class Authenticated(val peer: AuthenticatedPeer, val leftover: ByteArray) : MachineAction
}

internal interface TlsAuthMachine { fun handle(event: MachineEvent): List<MachineAction> }

// ---- acceptor ----

internal class AcceptorMachine(private val env: TlsAuthEnvironment) : TlsAuthMachine {
    private enum class State { AWAIT_TLS, AWAIT_HELLO, AWAIT_SIGNATURE, AWAIT_DIALER, FINISHED }
    private var state = State.AWAIT_TLS
    private var facts: TlsFacts? = null
    private var buffer = ByteArray(0)
    private var permit: SigningPermit? = null
    private var dialerId = ""
    private var version = TlsAuthLimits.PROTOCOL_VERSION
    private var pin: PinnedPeer? = null

    private fun fail(reason: LocalReason): List<MachineAction> {
        state = State.FINISHED
        permit?.settle(false)                    // the charge stays: only a completed tls.auth releases it
        permit = null
        return listOf(MachineAction.CloseSilently(reason, env.limits.silentCloseDeadlineSeconds))
    }

    private fun context(role: Role, pin: PinnedPeer, f: TlsFacts) = TlsAuthContext.bytes(role, version, TlsAuthLimits.PURPOSE_CONTROL, dialerId, env.ownDeviceId, dialerLeaf = f.peerLeafPublicKey,
        acceptorLeaf = f.ownLeafPublicKey, dialerIdentity = pin.identityKey, acceptorIdentity = env.ownIdentityKey, exporter = f.exporter)

    /**
     * Re-read at every decision point (TOCTOU): the pin must be the same and no revocation may be pending. null = still valid; otherwise the reason to refuse. Fail closed:
     * an unavailable store refuses (STORE_UNAVAILABLE), it is never read as "valid".
     */
    private fun invalidReason(pin: PinnedPeer): LocalReason? {
        val current = when (val lookup = env.pins.lookup(dialerId)) {
            is PinLookup.Pinned -> lookup.peer
            PinLookup.Absent -> return LocalReason.REVOKED
            PinLookup.Unavailable -> return LocalReason.STORE_UNAVAILABLE
        }
        if (current != pin) return LocalReason.REVOKED
        return when (env.revocations.status(dialerId)) {
            RevocationStatus.Clear -> null
            RevocationStatus.Pending -> LocalReason.REVOKED
            RevocationStatus.Unavailable -> LocalReason.STORE_UNAVAILABLE
        }
    }

    override fun handle(event: MachineEvent): List<MachineAction> {
        if (state == State.FINISHED) return emptyList()
        when (event) {
            is MachineEvent.TlsReady -> {
                if (state != State.AWAIT_TLS) return fail(LocalReason.PROTOCOL_VIOLATION)
                if (!event.facts.isUsable) return fail(LocalReason.MALFORMED)
                facts = event.facts; state = State.AWAIT_HELLO
                return listOf(MachineAction.StartTimer(TimerKind.HELLO_TIMEOUT, env.limits.helloTimeoutSeconds), MachineAction.StartTimer(TimerKind.HANDSHAKE_TIMEOUT, env.limits.handshakeTimeoutSeconds))
            }
            is MachineEvent.Timer -> return when (event.kind) {
                TimerKind.HELLO_TIMEOUT -> if (state == State.AWAIT_HELLO) fail(LocalReason.TIMEOUT) else emptyList()
                TimerKind.HANDSHAKE_TIMEOUT -> if (state == State.AWAIT_TLS) emptyList() else fail(LocalReason.TIMEOUT)
            }
            MachineEvent.PeerClosed -> return fail(LocalReason.PEER_CLOSED)
            is MachineEvent.RevocationChanged ->
                return if ((state == State.AWAIT_SIGNATURE || state == State.AWAIT_DIALER) && event.deviceId == dialerId) fail(LocalReason.REVOKED) else emptyList()
            is MachineEvent.Signature -> {
                val p = pin
                if (state != State.AWAIT_SIGNATURE || p == null) return emptyList()
                val outcome = event.outcome
                if (outcome !is SignOutcome.Signed) return fail(LocalReason.KEY_REFUSED)
                invalidReason(p)?.let { return fail(it) }                    // forget or unpin while the signer worked
                state = State.AWAIT_DIALER
                return listOf(MachineAction.Send(TlsAuthCodec.encode(TlsAuthFrame.AuthAcceptor(outcome.der))))
            }
            is MachineEvent.Bytes -> {
                val f = facts
                if (state == State.AWAIT_TLS || f == null) return fail(LocalReason.NOT_READY)
                buffer += event.data
                return when (state) {
                    State.AWAIT_HELLO -> receiveHello(f)
                    State.AWAIT_SIGNATURE -> fail(LocalReason.PROTOCOL_VIOLATION)   // the dialer must wait for auth_acceptor
                    State.AWAIT_DIALER -> receiveDialer(f)
                    else -> emptyList()
                }
            }
        }
    }

    private fun receiveHello(f: TlsFacts): List<MachineAction> {
        val result = try { TlsAuthCodec.decode(buffer, env.limits.preAuthFrameCap) } catch (e: FrameDecodeException) { return fail(LocalReason.MALFORMED) } ?: return emptyList()
        buffer = result.rest
        val hello = result.frame as? TlsAuthFrame.Hello ?: return fail(LocalReason.NOT_HELLO)
        if (buffer.isNotEmpty()) return fail(LocalReason.PROTOCOL_VIOLATION)    // pipelined bytes behind hello
        if (hello.version < env.limits.minimumVersion || hello.version > TlsAuthLimits.PROTOCOL_VERSION) return fail(LocalReason.UNSUPPORTED_VERSION)
        if (hello.acceptorId != env.ownDeviceId) return fail(LocalReason.WRONG_ACCEPTOR)
        if (hello.dialerId == hello.acceptorId) return fail(LocalReason.MALFORMED)
        val found = when (val lookup = env.pins.lookup(hello.dialerId)) {
            is PinLookup.Pinned -> lookup.peer
            PinLookup.Absent -> return fail(LocalReason.UNPINNED_DIALER)
            PinLookup.Unavailable -> return fail(LocalReason.STORE_UNAVAILABLE)
        }
        if (found.identityKey.size != 65 || found.identityKey.contentEquals(env.ownIdentityKey)) return fail(LocalReason.UNPINNED_DIALER)
        when (env.revocations.status(hello.dialerId)) {
            RevocationStatus.Clear -> {}
            RevocationStatus.Pending -> return fail(LocalReason.REVOKED)
            RevocationStatus.Unavailable -> return fail(LocalReason.STORE_UNAVAILABLE)
        }
        permit = env.budget.reserve(f.remote.address) ?: return fail(LocalReason.BUDGET_EXHAUSTED)
        dialerId = hello.dialerId; version = hello.version; pin = found
        state = State.AWAIT_SIGNATURE
        return listOf(MachineAction.RequestSignature(context(Role.ACCEPTOR, found, f), SignInteraction.FORBIDDEN))
    }

    private fun receiveDialer(f: TlsFacts): List<MachineAction> {
        val p = pin ?: return fail(LocalReason.PROTOCOL_VIOLATION)
        val result = try { TlsAuthCodec.decode(buffer, env.limits.preAuthFrameCap) } catch (e: FrameDecodeException) { return fail(LocalReason.MALFORMED) } ?: return emptyList()
        buffer = result.rest
        val frame = result.frame as? TlsAuthFrame.AuthDialer ?: return fail(LocalReason.PROTOCOL_VIOLATION)
        if (buffer.isNotEmpty()) return fail(LocalReason.PROTOCOL_VIOLATION)    // bytes behind auth_dialer: the dialer cannot send data before ok
        invalidReason(p)?.let { return fail(it) }
        if (!P256Verifier.verify(p.identityKey, context(Role.DIALER, p, f), frame.signature)) return fail(LocalReason.BAD_DIALER_SIGNATURE)
        invalidReason(p)?.let { return fail(it) }                              // once more immediately before ok
        permit?.settle(true)                                                   // releases the charge and makes the address known, in memory only
        permit = null
        state = State.FINISHED
        return listOf(MachineAction.Send(TlsAuthCodec.encode(TlsAuthFrame.Ok)), MachineAction.Authenticated(AuthenticatedPeer(dialerId, p.identityKey, connectionIdOf(f)), ByteArray(0)))
    }
}

// ---- dialer ----

internal class DialerMachine(private val env: TlsAuthEnvironment, private val intended: String) : TlsAuthMachine {
    private enum class State { AWAIT_TLS, AWAIT_ACCEPTOR, AWAIT_SIGNATURE, AWAIT_OK, FINISHED }
    private var state = State.AWAIT_TLS
    private var facts: TlsFacts? = null
    private var buffer = ByteArray(0)
    private var pin: PinnedPeer? = null

    private fun fail(failure: TlsAuthFailure): List<MachineAction> { state = State.FINISHED; return listOf(MachineAction.Close(failure)) }
    private fun refused(): TlsAuthFailure = TlsAuthFailure.EndpointRefused(facts?.remote ?: Endpoint(RemoteAddress.of(ByteArray(4)), 0))

    private fun context(role: Role, pin: PinnedPeer, f: TlsFacts) = TlsAuthContext.bytes(role, TlsAuthLimits.PROTOCOL_VERSION, TlsAuthLimits.PURPOSE_CONTROL, env.ownDeviceId, intended,
        f.ownLeafPublicKey, f.peerLeafPublicKey, env.ownIdentityKey, pin.identityKey, f.exporter)

    /**
     * CR-2: the dialer's decisions on the revocation record and the pin. Pending and Absent are FACTS the device holds (permanent); Unavailable is a store that could not answer
     * now (transient). Every branch FAILS CLOSED: nothing proceeds to a hello, a signature or Authenticated on Unavailable.
     */
    private fun revocationBlock(): List<MachineAction>? = when (env.revocations.status(intended)) {
        RevocationStatus.Clear -> null
        RevocationStatus.Pending -> fail(TlsAuthFailure.Permanent(PermanentReason.REVOCATION_PENDING))
        RevocationStatus.Unavailable -> fail(TlsAuthFailure.Transient(TransientReason.STORE_UNAVAILABLE))
    }

    /** null when the pin is still exactly [p]; Absent or a different pin is permanent (a fact), Unavailable is transient. */
    private fun samePinOrFail(p: PinnedPeer): List<MachineAction>? = when (val lookup = env.pins.lookup(intended)) {
        is PinLookup.Pinned -> if (lookup.peer == p) null else fail(TlsAuthFailure.Permanent(PermanentReason.NO_PIN))
        PinLookup.Absent -> fail(TlsAuthFailure.Permanent(PermanentReason.NO_PIN))
        PinLookup.Unavailable -> fail(TlsAuthFailure.Transient(TransientReason.STORE_UNAVAILABLE))
    }

    override fun handle(event: MachineEvent): List<MachineAction> {
        if (state == State.FINISHED) return emptyList()
        when (event) {
            is MachineEvent.TlsReady -> {
                if (state != State.AWAIT_TLS || !event.facts.isUsable) return fail(TlsAuthFailure.Transient(TransientReason.NETWORK))
                facts = event.facts
                revocationBlock()?.let { return it }                               // never dial a revoked peer
                state = State.AWAIT_ACCEPTOR
                val hello = TlsAuthCodec.encode(TlsAuthFrame.Hello(TlsAuthLimits.PROTOCOL_VERSION, env.ownDeviceId, intended))
                return listOf(MachineAction.Send(hello), MachineAction.StartTimer(TimerKind.HANDSHAKE_TIMEOUT, env.limits.handshakeTimeoutSeconds))
            }
            is MachineEvent.Timer -> return if (event.kind == TimerKind.HANDSHAKE_TIMEOUT) fail(TlsAuthFailure.Transient(TransientReason.NETWORK)) else emptyList()
            MachineEvent.PeerClosed -> return fail(TlsAuthFailure.Transient(if (state == State.AWAIT_SIGNATURE) TransientReason.NETWORK else TransientReason.ACCEPTOR_CLOSED_SILENTLY))
            is MachineEvent.RevocationChanged -> return if (event.deviceId == intended) fail(TlsAuthFailure.Permanent(PermanentReason.REVOCATION_PENDING)) else emptyList()
            is MachineEvent.Signature -> {
                val p = pin
                if (state != State.AWAIT_SIGNATURE || p == null) return emptyList()
                return when (val outcome = event.outcome) {
                    SignOutcome.UserInteractionRequired -> fail(TlsAuthFailure.KeyNeedsUserInteraction)
                    is SignOutcome.TemporarilyUnavailable -> fail(TlsAuthFailure.Transient(TransientReason.KEY_TEMPORARILY_UNAVAILABLE))
                    is SignOutcome.PermanentFailure -> fail(TlsAuthFailure.KeyFailed(outcome.reason))
                    is SignOutcome.Signed -> {
                        revocationBlock()?.let { return it }                               // forget while the signer worked
                        samePinOrFail(p)?.let { return it }
                        state = State.AWAIT_OK
                        listOf(MachineAction.Send(TlsAuthCodec.encode(TlsAuthFrame.AuthDialer(outcome.der))))
                    }
                }
            }
            is MachineEvent.Bytes -> {
                val f = facts
                if (state == State.AWAIT_TLS || f == null) return fail(TlsAuthFailure.Transient(TransientReason.NETWORK))
                buffer += event.data
                return when (state) {
                    State.AWAIT_ACCEPTOR -> receiveAcceptor(f)
                    State.AWAIT_SIGNATURE -> fail(refused())            // the acceptor must wait for auth_dialer
                    State.AWAIT_OK -> receiveOk()
                    else -> emptyList()
                }
            }
        }
    }

    private fun receiveAcceptor(f: TlsFacts): List<MachineAction> {
        val result = try { TlsAuthCodec.decode(buffer, env.limits.preAuthFrameCap) } catch (e: FrameDecodeException) { return fail(refused()) } ?: return emptyList()
        buffer = result.rest
        val frame = result.frame as? TlsAuthFrame.AuthAcceptor ?: return fail(refused())
        if (buffer.isNotEmpty()) return fail(refused())                    // pipelined bytes behind auth_acceptor
        val found = when (val lookup = env.pins.lookup(intended)) {
            is PinLookup.Pinned -> lookup.peer
            PinLookup.Absent -> return fail(TlsAuthFailure.Permanent(PermanentReason.NO_PIN))
            PinLookup.Unavailable -> return fail(TlsAuthFailure.Transient(TransientReason.STORE_UNAVAILABLE))
        }
        if (found.identityKey.size != 65) return fail(TlsAuthFailure.Permanent(PermanentReason.NO_PIN))
        revocationBlock()?.let { return it }
        // The acceptor proves itself first; a rogue answer ends here and the dialer never signs.
        if (!P256Verifier.verify(found.identityKey, context(Role.ACCEPTOR, found, f), frame.signature)) return fail(refused())
        pin = found; state = State.AWAIT_SIGNATURE
        return listOf(MachineAction.RequestSignature(context(Role.DIALER, found, f), SignInteraction.FORBIDDEN))
    }

    private fun receiveOk(): List<MachineAction> {
        val result = try { TlsAuthCodec.decode(buffer, env.limits.preAuthFrameCap) } catch (e: FrameDecodeException) { return fail(refused()) } ?: return emptyList()
        val p = pin
        if (result.frame != TlsAuthFrame.Ok || p == null) return fail(refused())
        // TA-2: the last look before success. A Forget or a pin change since the signature must not end in Authenticated (the acceptor does the same before it sends ok).
        revocationBlock()?.let { return it }
        samePinOrFail(p)?.let { return it }
        state = State.FINISHED
        buffer = ByteArray(0)
        return listOf(MachineAction.Authenticated(AuthenticatedPeer(intended, p.identityKey, connectionIdOf(facts)), result.rest))   // bytes behind ok are application data
    }
}
