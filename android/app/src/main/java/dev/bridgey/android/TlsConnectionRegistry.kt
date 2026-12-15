package dev.bridgey.android

import dev.bridgey.core.tlsauth.AuthOutcome
import dev.bridgey.core.tlsauth.ClaimedChannel
import dev.bridgey.core.tlsauth.TlsAuthEnvironment
import dev.bridgey.core.tlsauth.LocalReason
import dev.bridgey.core.tlsauth.PermanentKeyReason
import dev.bridgey.core.tlsauth.PermanentReason
import dev.bridgey.core.tlsauth.TlsAuthFailure
import dev.bridgey.core.tlsauth.TransientReason
import dev.bridgey.core.tlsauth.PinDirectory
import dev.bridgey.core.tlsauth.PinLookup
import dev.bridgey.core.tlsauth.PinnedPeer
import dev.bridgey.core.tlsauth.RevocationStatus
import dev.bridgey.core.tlsauth.RevocationView
import dev.bridgey.core.tlsauth.SecureChannel

// THE LIFECYCLE OWNER of TLS connections (twin of TlsConnectionRegistry.swift). It owns attempts (a handshake and the session it may become), their tokens and their
// states. It does not decide who wins between two connections (ConnectionArbitration does, the same rule PeerSessionManager uses), it does not own the app's sessions
// (PeerSessionManager does).
//
// SERIALIZATION AND LOCK ORDER (Android). State lives under ONE monitor, `lock`. Side effects (closing a channel, cancelling a handshake, calling the sink) run after the
// monitor is released, so no callback can re-enter while it is held. Order of acquisition, outermost first:
//     TrustTransactions.lock  ->  TlsConnectionRegistry.lock  ->  RevocationLedger monitor  ->  AndroidTrustRegistry monitor  ->  BridgeySettings monitor  ->  SharedPreferences
// (the ledger, trust registry and settings monitors are leaves: none of them calls out while holding its monitor; RevocationLedger.recover runs its removal callback BEFORE
// taking its monitor, and the recovery effects run after the trust transaction returned)
// `register` runs its validate-and-commit inside `transaction`, which production wires to `trust.underLock { }`, so a Forget (which holds the trust lock for all its steps)
// is either entirely before the registration or entirely after it. Nothing here ever takes the trust lock while holding `lock`, `abort` takes only `lock`, and nothing waits
// for another thread while holding either, so there is no cycle.
//
// LINEARIZATION POINTS
//  - registration: the commit inside `register`, after the LAST read of revocation, identity and pin, in the same critical section.
//  - Forget: the durable revocation entry (RevocationLedger.begin), after which the pin is hidden (AndroidTrustRegistry.identityKey). From then on `validateForUse` fails for
//    every session of that peer; `abort` (called from the Forget lifecycle's endSession effect) also closes them. An operation that passed the gate before may finish;
//    none starts after.
//
// TRUST GENERATION (C2.2, M2): a registered session also captures AndroidTrustRegistry.trustGeneration (read BEFORE the pin, in the same critical section) and the identity
// key it started with. The use gate requires both to be unchanged, besides the pin. So a pin that changes and comes back (A -> B -> A), a Forget followed by a new pairing
// with the same key and a Reset identity can never make a stale session valid again, whether or not any `abort` hook ran.
//
// REQUIRED TRANSACTION (C2.2, M1): the constructor is private. Production creates a registry only through `create(environment, trust)`, which wires `trust.underLock`; there
// is no default and no no-op. `createForTest` exists for tests that need another transaction, and a test (TlsConnectionRegistryHardeningTest) fails if any production source
// mentions it.
//
// EVENTS (C2.2, M4): the sink hears about a session only through ONE ordered queue. An event is appended under `lock` at the moment its state transition happens (registered at
// the commit, ended inside `finishLocked`, a loser's ended before the winner's registered) and the queue is drained OUTSIDE `lock`, by one thread at a time, so for one session
// `sessionRegistered` always comes before `sessionEnded`. A session that ended before its registration was published is never presented as active: neither event reaches the
// sink. A callback may re-enter the registry; it never runs under `lock`. Events are delivered on the thread that happened to drain them.
//
// CLOSE (C2.2, M3): the core `SecureChannel.onClosed` replays a close that already happened, so installing the handler after the commit cannot lose it; a replayed close ends
// the session, which frees the per-peer slot.
//
// C2.6 HARDENING (K1, K2, K4, K5, K7, K8):
//  - THREADS (K1): all registry state lives under `lock`; every entry point may be called from any thread (stream, timer, Forget). The handshake core serializes its own events
//    (HandshakeSession.feed is a mailbox), so a cancellation from Forget cannot race the stream thread.
//  - IDENTITY (K2, K4): the registry takes a TlsIdentityLifecycle, not a closure. It reads the lifecycle's CACHED key (no Keystore call on the hot path) and tells the four
//    states apart: ROTATING and UNAVAILABLE are transient refusals, RECOVERY_REQUIRED and a changed key are permanent ones.
//  - FAILURES (K5): an attempt that ends carries a TlsEnd, its TlsFailureClass (TRANSIENT, PERMANENT, NEUTRAL) and, where the core's classification exists, the
//    TlsAuthFailure the existing DefaultReconnectPlanner takes. The registry schedules nothing; the retry owner reads `attemptEnd(id)` or the sink's `attemptEnded`.
//    A failure callback never ends a REGISTERED session (only close, abort, the gate or the peer do).
//  - EXCEPTIONS (K7): every external callback (cancel, channel close, sink) runs in its own try/catch, so one throwing callback cannot skip the others, the channel close or
//    the event drain; the exception is passed to `onInternalError` and the lifecycle continues.
//  - SIDE EFFECTS vs THE TRUST LOCK (K8): the authorization decision is made under the transaction by `evaluate` (pure: it reads, it never ends anything); the cleanup it
//    asks for (`finish`) runs after the transaction returned. No channel close, cancel or sink callback runs while the trust lock is held.
//
// TOKENS: every attempt has a unique id, never reused. Every asynchronous completion goes through this class and is applied only to a live attempt in a state that allows it;
// terminal states absorb everything. A late completion closes the channel it carries and changes nothing else.

/**
 * What the registry needs from an authenticated channel. The core's `SecureChannel` is a sealed interface only the authenticator can implement; [CoreChannel] adapts it,
 * so a registry test can use a fake while production channels still come only from a finished `tls.auth`. The registry never lets the channel out: users get a [TlsSession].
 */
internal interface TlsAuthenticatedChannel {
    val peerDeviceId: String
    val peerIdentityKey: ByteArray
    /** Names this connection (see AuthenticatedPeer.connectionId); two connections never share it, both ends of one do. */
    val connectionId: ByteArray
    fun send(payload: ByteArray)
    fun setReceiver(handler: (ByteArray) -> Unit)
    fun onClosed(handler: () -> Unit)
    fun close()
}

/**
 * Marks an API that exists for tests only. It is a RequiresOptIn at ERROR level and only the unit-test compilations opt in (app/build.gradle.kts), so production code that uses
 * one does not compile. (The earlier guard was a source scan; this is the compiler.)
 */
@RequiresOptIn(level = RequiresOptIn.Level.ERROR, message = "Test-only TLS API: production code must not use it")
@Retention(AnnotationRetention.BINARY)
internal annotation class TestOnlyTlsApi

/** UUID device ids are compared by VALUE (C2.7, K14): one canonical lowercase form; anything that is not a UUID has none and is rejected, never normalized. */
internal object DeviceIds {
    fun canonical(id: String): String? = try { java.util.UUID.fromString(id).takeIf { it.toString().equals(id, ignoreCase = true) }?.toString()?.lowercase() } catch (e: IllegalArgumentException) { null }
    fun same(a: String, b: String): Boolean { val x = canonical(a) ?: return false; return x == canonical(b) }
}

/** The claimed use of an authenticated channel: the registry is its owner. A channel that somebody else claimed first cannot be registered. */
internal class CoreChannel(private val channel: ClaimedChannel) : TlsAuthenticatedChannel {
    override val peerDeviceId get() = channel.peerDeviceId
    override val peerIdentityKey get() = channel.peerIdentityKey
    override val connectionId get() = channel.connectionId
    override fun send(payload: ByteArray) = channel.send(payload)
    override fun setReceiver(handler: (ByteArray) -> Unit) = channel.setReceiver(handler)
    override fun onClosed(handler: () -> Unit) = channel.onClosed(handler)
    override fun close() = channel.close()
}

/** The Forget lifecycle and Reset Identity talk to the registry through this, nothing else. */
internal interface TlsSessionTerminating {
    /** Ends every attempt and session of this device and tells running handshakes about the revocation. Idempotent. */
    fun abort(deviceId: String)

    /** Ends everything (Reset identity). Idempotent. */
    fun abortAll()
}

@JvmInline
internal value class TlsAttemptId(val value: Long)

internal enum class TlsEnd {
    TRANSPORT_FAILED, AUTHENTICATION_FAILED, NO_PIN, PIN_CHANGED, TRUST_CHANGED, TRANSACTION_FAILED, REVOKED, IDENTITY_CHANGED,
    IDENTITY_UNAVAILABLE, IDENTITY_ROTATING, IDENTITY_INVALID, DUPLICATE, SUPERSEDED, ABORTED, PEER_CLOSED, LOCAL_CLOSE,
    /** The pin or revocation store could not answer (CR-2): fail closed, retry later. */
    STORE_UNAVAILABLE,
}

/** What the retry owner may infer from an ended attempt. NEUTRAL: nothing (cancellation, local close, losing an arbitration). */
internal enum class TlsFailureClass { TRANSIENT, PERMANENT, NEUTRAL }

/**
 * Why an attempt or session ended, in the terms of the retry owner. [planner] is the input of the EXISTING `ReconnectPlanner.next(failure, attempt)` where one exists (the
 * core's own classification for a failed authentication, a derived one for the registry's own refusals); it is null when the planner has no input for this end.
 */
internal class TlsAttemptEnd(val end: TlsEnd, val failureClass: TlsFailureClass, val planner: TlsAuthFailure? = null) {
    companion object {
        fun of(end: TlsEnd): TlsAttemptEnd = when (end) {
            TlsEnd.TRANSPORT_FAILED -> TlsAttemptEnd(end, TlsFailureClass.TRANSIENT, TlsAuthFailure.Transient(TransientReason.NETWORK))
            TlsEnd.PEER_CLOSED -> TlsAttemptEnd(end, TlsFailureClass.TRANSIENT, TlsAuthFailure.Transient(TransientReason.NETWORK))
            TlsEnd.TRANSACTION_FAILED -> TlsAttemptEnd(end, TlsFailureClass.TRANSIENT, null)
            TlsEnd.IDENTITY_UNAVAILABLE, TlsEnd.IDENTITY_ROTATING -> TlsAttemptEnd(end, TlsFailureClass.TRANSIENT, TlsAuthFailure.Transient(TransientReason.KEY_TEMPORARILY_UNAVAILABLE))
            TlsEnd.STORE_UNAVAILABLE -> TlsAttemptEnd(end, TlsFailureClass.TRANSIENT, TlsAuthFailure.Transient(TransientReason.STORE_UNAVAILABLE))
            TlsEnd.NO_PIN -> TlsAttemptEnd(end, TlsFailureClass.PERMANENT, TlsAuthFailure.Permanent(PermanentReason.NO_PIN))
            TlsEnd.REVOKED -> TlsAttemptEnd(end, TlsFailureClass.PERMANENT, TlsAuthFailure.Permanent(PermanentReason.REVOCATION_PENDING))
            TlsEnd.TRUST_CHANGED -> TlsAttemptEnd(end, TlsFailureClass.PERMANENT, TlsAuthFailure.Permanent(PermanentReason.FORGOTTEN))
            TlsEnd.IDENTITY_INVALID -> TlsAttemptEnd(end, TlsFailureClass.PERMANENT, TlsAuthFailure.KeyFailed(PermanentKeyReason.KEY_INVALIDATED))
            TlsEnd.PIN_CHANGED, TlsEnd.IDENTITY_CHANGED, TlsEnd.AUTHENTICATION_FAILED -> TlsAttemptEnd(end, TlsFailureClass.PERMANENT, null)
            TlsEnd.DUPLICATE, TlsEnd.SUPERSEDED, TlsEnd.ABORTED, TlsEnd.LOCAL_CLOSE -> TlsAttemptEnd(end, TlsFailureClass.NEUTRAL, null)
        }

        /** The existing classification of a failed authentication, carried unchanged to the planner. A rejection (wrong signature, no pin match) is PERMANENT for this attempt. */
        fun of(failure: TlsAuthFailure): TlsAttemptEnd = when (failure) {
            is TlsAuthFailure.Transient -> TlsAttemptEnd(TlsEnd.AUTHENTICATION_FAILED, TlsFailureClass.TRANSIENT, failure)
            TlsAuthFailure.KeyNeedsUserInteraction -> TlsAttemptEnd(TlsEnd.AUTHENTICATION_FAILED, TlsFailureClass.TRANSIENT, failure)
            is TlsAuthFailure.EndpointRefused, is TlsAuthFailure.KeyFailed, is TlsAuthFailure.Permanent -> TlsAttemptEnd(TlsEnd.AUTHENTICATION_FAILED, TlsFailureClass.PERMANENT, failure)
        }

        /** The acceptor's silent refusal. A bare close or a timeout infers nothing (NEUTRAL: no retry from the closure alone); a reason that is a fact decides. */
        fun of(reason: LocalReason): TlsAttemptEnd = when (reason) {
            LocalReason.PEER_CLOSED, LocalReason.TIMEOUT, LocalReason.NOT_READY -> TlsAttemptEnd(TlsEnd.AUTHENTICATION_FAILED, TlsFailureClass.NEUTRAL, null)
            LocalReason.KEY_REFUSED -> TlsAttemptEnd(TlsEnd.AUTHENTICATION_FAILED, TlsFailureClass.TRANSIENT, TlsAuthFailure.Transient(TransientReason.KEY_TEMPORARILY_UNAVAILABLE))
            LocalReason.STORE_UNAVAILABLE -> TlsAttemptEnd(TlsEnd.STORE_UNAVAILABLE, TlsFailureClass.TRANSIENT, TlsAuthFailure.Transient(TransientReason.STORE_UNAVAILABLE))
            LocalReason.BUDGET_EXHAUSTED -> TlsAttemptEnd(TlsEnd.AUTHENTICATION_FAILED, TlsFailureClass.TRANSIENT, TlsAuthFailure.Transient(TransientReason.ACCEPTOR_BUDGET))
            LocalReason.REVOKED -> TlsAttemptEnd(TlsEnd.REVOKED, TlsFailureClass.PERMANENT, TlsAuthFailure.Permanent(PermanentReason.REVOCATION_PENDING))
            LocalReason.UNPINNED_DIALER -> TlsAttemptEnd(TlsEnd.NO_PIN, TlsFailureClass.PERMANENT, TlsAuthFailure.Permanent(PermanentReason.NO_PIN))
            else -> TlsAttemptEnd(TlsEnd.AUTHENTICATION_FAILED, TlsFailureClass.PERMANENT, null)
        }
    }
}

internal sealed interface TlsAttemptState {
    object Connecting : TlsAttemptState
    object Authenticating : TlsAttemptState

    /** Registered and usable (through its [TlsSession] and the gate only). */
    object Authenticated : TlsAttemptState

    /** An authenticated session that ended. */
    data class Closed(val reason: TlsEnd) : TlsAttemptState

    /** An attempt that never became a session. */
    data class Rejected(val reason: TlsEnd) : TlsAttemptState
}

internal interface TlsSessionSink {
    fun sessionRegistered(session: TlsSession)
    fun sessionEnded(session: TlsSession, reason: TlsEnd)

    /** An attempt that never became a session ended: the retry owner's input. Delivered in order with the session events. */
    fun attemptEnded(id: TlsAttemptId, expectedPeer: String?, end: TlsAttemptEnd) {}
}

/**
 * One application operation of an authenticated peer: the delivery of one received message to the application. It exists only if the session was valid when the operation
 * STARTED ([TlsConnectionRegistry.enterOperation], one step with the check), and it can never become valid again once the trust behind it changed.
 *
 * What it guarantees, exactly:
 *  - a message is handed to the application only through an operation, so data that waited in a queue is authorized when it is dispatched, not when it arrived;
 *  - [isAuthorized] re-checks the whole gate (pin, trust generation, identity) at the moment it is asked;
 *  - [runGuarded] runs an action only if the operation is authorized, and the check and the action are ONE step relative to Forget: both run under the trust lock that Forget
 *    holds for all its steps. After Forget returns no guarded action of that peer is running or will run. The action must be short and must not block or wait for another
 *    thread (it holds the trust lock); it may call the registry, not the other way round (lock order: trust lock -> registry lock);
 *  - what it does NOT guarantee: code that runs outside [runGuarded] after the operation started may finish after Forget returned (an operation that started is not
 *    cancelled; a Kotlin lambda cannot be). Irreversible effects must be inside [runGuarded].
 */
internal class TlsOperation internal constructor(
    val id: TlsAttemptId,
    val peerDeviceId: String,
    private val registry: TlsConnectionRegistry,
) {
    val isAuthorized: Boolean get() = registry.validateForUse(id)

    /** null (the action did not run) when the operation is no longer authorized. */
    fun <T> runGuarded(action: () -> T): T? = registry.runGuarded(id, action)
}

/** The only handle to an authenticated channel. Every operation passes the gate of the registry first. */
internal class TlsSession internal constructor(
    val id: TlsAttemptId,
    val peerDeviceId: String,
    private val channel: TlsAuthenticatedChannel,
    private val registry: TlsConnectionRegistry,
) {
    val isUsable: Boolean get() = registry.validateForUse(id)
    /** SHA-256 of this connection's TLS exporter: both ends compute the same value (the session id of the control connection). */
    val connectionId: ByteArray get() = channel.connectionId

    /** False (nothing sent) when the session is no longer valid. A send that passed the gate completes even if a Forget starts right after. */
    fun send(payload: ByteArray): Boolean {
        if (!registry.validateForUse(id)) return false
        channel.send(payload)
        return true
    }

    /**
     * Every received message becomes an application operation at the moment it is DISPATCHED (queued bytes included): the session is validated then, and the handler gets the
     * operation. After the trust behind the session is gone, bytes are dropped and the handler is never called.
     */
    fun setReceiver(handler: (ByteArray, TlsOperation) -> Unit) {
        channel.setReceiver { bytes -> registry.enterOperation(id)?.let { handler(bytes, it) } }
    }

    fun close() = registry.close(id)

    internal fun closeChannel() = channel.close()
}

internal class TlsConnectionRegistry private constructor(
    private val environment: Environment,
    /** Wraps the validate-and-commit of a registration. Required; production passes `trust.underLock`. */
    private val transaction: (() -> Unit) -> Unit,
) : TlsSessionTerminating {
    class Environment(
        val localDeviceId: String,
        val pins: PinDirectory,
        val revocations: RevocationView,
        /** This device's identity lifecycle: mandatory. The registry reads its cached key and its state; it never reads the Keystore. */
        val identity: TlsIdentityLifecycle,
        /** AndroidTrustRegistry.trustGeneration: moves on every change of what a device is trusted with. */
        val trustGeneration: (String) -> Long,
    )

    companion object {
        /** The only production way to get a registry: registration runs under the trust lock Forget holds for all its steps. */
        fun create(environment: Environment, trust: TrustTransactions): TlsConnectionRegistry =
            TlsConnectionRegistry(environment, { body -> trust.underLock { body() } })

        /** For tests that need another transaction (a latch, a failing one). Production code must not use it. */
        @TestOnlyTlsApi
        internal fun createForTest(environment: Environment, transaction: (() -> Unit) -> Unit): TlsConnectionRegistry = TlsConnectionRegistry(environment, transaction)
    }

    private class Record(
        var state: TlsAttemptState,
        val initiatedLocally: Boolean,
        val expectedPeer: String?,
        val identityKey: ByteArray,
        /** null argument: end the handshake (close its stream). A device id: that device was revoked (HandshakeHandle.revocationChanged). */
        val cancel: (String?) -> Unit,
    ) {
        var channel: TlsAuthenticatedChannel? = null
        var session: TlsSession? = null
        var peer: String? = null
        var pin: PinnedPeer? = null
        var generation: Long = 0
        var connectionId = ByteArray(0)
    }

    private sealed interface Event {
        class Registered(val session: TlsSession) : Event
        class Ended(val session: TlsSession, val reason: TlsEnd) : Event
        class AttemptEnded(val id: TlsAttemptId, val expectedPeer: String?, val end: TlsAttemptEnd) : Event
    }

    /** The decision of the use gate, made without side effects. */
    private sealed interface Gate {
        object Valid : Gate
        object Unknown : Gate
        class Invalid(val reason: TlsEnd) : Gate
    }

    private val lock = Any()
    private val records = HashMap<Long, Record>()
    private val winners = HashMap<String, Long>()
    private var nextToken = 0L
    private val finished = ArrayDeque<Triple<Long, TlsAttemptState, TlsAttemptEnd>>()
    private val events = ArrayDeque<Event>()
    private var draining = false
    /** Sessions whose registration was dropped because they had already ended: their `ended` event is dropped too. */
    private val suppressed = HashSet<Long>()
    @Volatile var sink: TlsSessionSink? = null
    /** Where a contained exception goes (a throwing sink, cancel or channel close). The lifecycle continues; production sets this to a logger. */
    @Volatile var onInternalError: (String, Throwable) -> Unit = { _, _ -> }

    // attempts

    /**
     * A new attempt for the authentication environment it will run with. null (nothing is created) unless the environment is consistent with this registry (C2.7, K13): its own
     * device id is this registry's, its identity key is the ACTIVE identity's, and the expected peer (if any) is a UUID. A caller that cannot get an attempt does not start a handshake.
     */
    fun beginAttempt(initiatedLocally: Boolean, expectedPeer: String?, authEnvironment: TlsAuthEnvironment, cancel: (String?) -> Unit): TlsAttemptId? {
        val identity = environment.identity.authorization() as? TlsIdentityAuthorization.Active ?: return null
        if (!DeviceIds.same(authEnvironment.ownDeviceId, environment.localDeviceId) || !identity.key.contentEquals(authEnvironment.ownIdentityKey)) return null
        return begin(initiatedLocally, expectedPeer, identity.key, cancel)
    }

    /** TEST ONLY: an attempt without an authentication environment. */
    @TestOnlyTlsApi
    fun beginAttempt(initiatedLocally: Boolean, expectedPeer: String?, identityKey: ByteArray, cancel: (String?) -> Unit): TlsAttemptId =
        begin(initiatedLocally, expectedPeer, identityKey, cancel) ?: TlsAttemptId(0)

    private fun begin(initiatedLocally: Boolean, expectedPeer: String?, identityKey: ByteArray, cancel: (String?) -> Unit): TlsAttemptId? = synchronized(lock) {
        val canonicalExpected = expectedPeer?.let { DeviceIds.canonical(it) ?: return null }
        nextToken += 1
        records[nextToken] = Record(TlsAttemptState.Connecting, initiatedLocally, canonicalExpected, identityKey, cancel)
        TlsAttemptId(nextToken)
    }

    fun state(id: TlsAttemptId): TlsAttemptState? = synchronized(lock) {
        records[id.value]?.state ?: finished.firstOrNull { it.first == id.value }?.second
    }

    /** How an ended attempt or session ended, for the retry owner (null while it is live or unknown). */
    fun attemptEnd(id: TlsAttemptId): TlsAttemptEnd? = synchronized(lock) { finished.firstOrNull { it.first == id.value }?.third }

    fun markAuthenticating(id: TlsAttemptId): Boolean = synchronized(lock) {
        val record = records[id.value] ?: return false
        if (record.state != TlsAttemptState.Connecting) return false
        record.state = TlsAttemptState.Authenticating
        true
    }

    /** The transport or the authentication failed. Ignored for a stale attempt, and NEVER ends a session that was already registered (only close, abort, the gate or the peer do). */
    fun attemptFailed(id: TlsAttemptId, reason: TlsEnd) = finishUnregistered(id.value, TlsAttemptEnd.of(reason))

    /**
     * The one entry for a finished `tls.auth`. A failure ends the attempt, classified for the retry owner (the core's own classification for a failed authentication); it never
     * ends a registered session. A success is registered (or rejected) and the channel is never left open on rejection.
     */
    fun complete(id: TlsAttemptId, outcome: AuthOutcome): TlsSession? = when (outcome) {
        is AuthOutcome.Authenticated -> {
            // Claiming makes the registry the channel's owner: a consumer that took the raw outcome and drove the channel first makes the claim fail, and nothing is registered.
            val claimed = outcome.channel.claim()
            if (claimed == null) { finishUnregistered(id.value, TlsAttemptEnd.of(TlsEnd.AUTHENTICATION_FAILED)); null } else register(id, CoreChannel(claimed))
        }
        is AuthOutcome.Failed -> { finishUnregistered(id.value, TlsAttemptEnd.of(outcome.failure)); null }
        is AuthOutcome.ClosedSilently -> { finishUnregistered(id.value, TlsAttemptEnd.of(outcome.reason)); null }
    }

    /**
     * The completion callback to hand to `TlsAuthenticator.authenticateAs…`: the raw `AuthOutcome` (and the `SecureChannel` in it) never passes through the caller's code, so
     * no application layer holds a channel that bypasses the gate. It never throws into the handshake thread (a contained exception goes to [onInternalError]).
     */
    fun completionFor(id: TlsAttemptId): (AuthOutcome) -> Unit = { outcome ->
        try { complete(id, outcome) } catch (t: Throwable) { onInternalError("completion of attempt ${id.value}", t) }
    }

    /**
     * TEST ONLY. Production code can register a channel only through [complete] / [completionFor], whose input is an `AuthOutcome` that only a successful `tls.auth` produces
     * (`SecureChannel` is sealed in the core). This entry takes any [TlsAuthenticatedChannel]; a test fails if any production source mentions it.
     */
    @TestOnlyTlsApi
    internal fun registerForTest(id: TlsAttemptId, channel: TlsAuthenticatedChannel): TlsSession? = register(id, channel)

    fun close(id: TlsAttemptId) = finish(id.value, TlsEnd.LOCAL_CLOSE)

    // registration (S1, S3, S4, S5)

    private fun register(id: TlsAttemptId, channel: TlsAuthenticatedChannel): TlsSession? {
        var registered: TlsSession? = null
        var rejection: TlsEnd? = null
        var stale = false
        val effects = mutableListOf<() -> Unit>()
        try {
            transaction {
                synchronized(lock) {
                    val record = records[id.value]
                    if (record == null || (record.state != TlsAttemptState.Connecting && record.state != TlsAttemptState.Authenticating)) { stale = true; return@synchronized }
                    val peer = channel.peerDeviceId
                    val canonicalPeer = DeviceIds.canonical(peer)                       // malformed ids are rejected, never normalized
                    if (canonicalPeer == null) { rejection = TlsEnd.AUTHENTICATION_FAILED; return@synchronized }
                    // The checks run in this order and the pin is read LAST, so that the commit follows the last read in the same critical section.
                    if (record.expectedPeer != null && record.expectedPeer != canonicalPeer) { rejection = TlsEnd.AUTHENTICATION_FAILED; return@synchronized }
                    when (environment.revocations.status(peer)) {
                        RevocationStatus.Clear -> {}
                        RevocationStatus.Pending -> { rejection = TlsEnd.REVOKED; return@synchronized }
                        RevocationStatus.Unavailable -> { rejection = TlsEnd.STORE_UNAVAILABLE; return@synchronized }
                    }
                    when (val identity = environment.identity.authorization()) {
                        is TlsIdentityAuthorization.Active -> if (!identity.key.contentEquals(record.identityKey)) { rejection = TlsEnd.IDENTITY_CHANGED; return@synchronized }
                        TlsIdentityAuthorization.Rotating -> { rejection = TlsEnd.IDENTITY_ROTATING; return@synchronized }
                        TlsIdentityAuthorization.Unavailable -> { rejection = TlsEnd.IDENTITY_UNAVAILABLE; return@synchronized }
                        TlsIdentityAuthorization.RecoveryRequired -> { rejection = TlsEnd.IDENTITY_INVALID; return@synchronized }
                    }
                    val generation = environment.trustGeneration(peer)              // before the pin: a change in between invalidates the session at its first use
                    val pin = when (val lookup = environment.pins.lookup(peer)) {
                        is PinLookup.Pinned -> lookup.peer
                        PinLookup.Absent -> { rejection = TlsEnd.NO_PIN; return@synchronized }
                        PinLookup.Unavailable -> { rejection = TlsEnd.STORE_UNAVAILABLE; return@synchronized }
                    }
                    if (!pin.identityKey.contentEquals(channel.peerIdentityKey)) { rejection = TlsEnd.PIN_CHANGED; return@synchronized }
                    // One connection per peer; the same rule as PeerSessionManager decides which one stays.
                    val winnerToken = winners[canonicalPeer]
                    val winner = winnerToken?.let { records[it] }
                    if (winnerToken != null && winner != null) {
                        val replaces = ConnectionArbitration.candidateReplaces(
                            environment.localDeviceId, peer,
                            existing = ConnectionArbitration.Side(winner.initiatedLocally, established = true, connectionId = winner.connectionId),
                            candidate = ConnectionArbitration.Side(record.initiatedLocally, established = true, connectionId = channel.connectionId),
                        )
                        // The decision is a PURE function of (canonical ids, initiators, connection ids): the peer evaluates the same inputs and reaches the same winner. A decision from local
                        // timing (a "silent winner is suspect" rule) is NOT allowed here: the two ends would not agree (C2.8, F4). A dead winner is freed by its own close.
                        if (!replaces) { rejection = TlsEnd.DUPLICATE; return@synchronized }
                        effects += finishLocked(winnerToken, TlsAttemptEnd.of(TlsEnd.SUPERSEDED))       // the loser ends in the SAME critical section the winner commits in
                    }
                    // Commit.
                    val session = TlsSession(id, peer, channel, this)
                    record.state = TlsAttemptState.Authenticated
                    record.channel = channel
                    record.session = session
                    record.peer = peer
                    record.pin = pin
                    record.generation = generation
                    record.connectionId = channel.connectionId
                    winners[canonicalPeer] = id.value
                    events.addLast(Event.Registered(session))
                    registered = session
                }
            }
        } catch (t: Throwable) {
            // The transaction itself failed (for example it could not take the trust lock): nothing was committed, nothing is published, the channel is closed.
            finishUnregistered(id.value, TlsAttemptEnd.of(TlsEnd.TRANSACTION_FAILED), closing = channel)
            throw t
        }
        if (stale) { safely("close of a late channel") { channel.close() }; return null }     // a late completion: the attempt is over, publish nothing
        rejection?.let { finishUnregistered(id.value, TlsAttemptEnd.of(it), closing = channel); return null }
        runEffects(effects)                                                    // closes the loser's channel; its `ended` event is already queued before our `registered`
        val session = registered ?: return null
        safely("install onClosed") { channel.onClosed { finish(id.value, TlsEnd.PEER_CLOSED) } }     // a close that already happened is replayed here
        drainEvents()
        return session
    }

    // use gate (S2)

    /**
     * The gate's DECISION, without side effects: valid only for a registered session whose peer is still pinned with the key it was registered with, whose trust generation is
     * unchanged and whose identity is still the ACTIVE one it started with. Safe to call inside the trust transaction.
     */
    private fun evaluate(id: TlsAttemptId): Gate {
        val peer: String; val pin: PinnedPeer; val generation: Long; val identityKey: ByteArray
        synchronized(lock) {
            val record = records[id.value]
            if (record == null || record.state != TlsAttemptState.Authenticated) return Gate.Unknown
            peer = record.peer ?: return Gate.Unknown; pin = record.pin ?: return Gate.Unknown
            generation = record.generation; identityKey = record.identityKey
        }
        when (val identity = environment.identity.authorization()) {
            is TlsIdentityAuthorization.Active -> if (!identity.key.contentEquals(identityKey)) return Gate.Invalid(TlsEnd.IDENTITY_CHANGED)
            TlsIdentityAuthorization.Rotating -> return Gate.Invalid(TlsEnd.IDENTITY_ROTATING)
            TlsIdentityAuthorization.Unavailable -> return Gate.Invalid(TlsEnd.IDENTITY_UNAVAILABLE)
            TlsIdentityAuthorization.RecoveryRequired -> return Gate.Invalid(TlsEnd.IDENTITY_INVALID)
        }
        // The pin first, then the generation: a pin that changed and came back (A -> B -> A) between the two reads is caught by the generation read AFTER it.
        val current = when (val lookup = environment.pins.lookup(peer)) {
            is PinLookup.Pinned -> lookup.peer
            PinLookup.Absent -> return Gate.Invalid(TlsEnd.NO_PIN)
            PinLookup.Unavailable -> return Gate.Invalid(TlsEnd.STORE_UNAVAILABLE)        // fail closed: the session ends, as a TRANSIENT end (the owner redials)
        }
        if (environment.trustGeneration(peer) != generation) return Gate.Invalid(TlsEnd.TRUST_CHANGED)
        if (current != pin) return Gate.Invalid(TlsEnd.PIN_CHANGED)
        return Gate.Valid
    }

    /** True only for a valid session. An invalid one is ended (and closed) HERE, after the decision: callers that hold the trust lock use [evaluate] instead. */
    fun validateForUse(id: TlsAttemptId): Boolean = when (val gate = evaluate(id)) {
        Gate.Valid -> true
        Gate.Unknown -> false
        is Gate.Invalid -> { finish(id.value, gate.reason); false }
    }

    /** The start of an application operation: the check and the creation of the operation are one step. null when the session is not (or no longer) valid. */
    fun enterOperation(id: TlsAttemptId): TlsOperation? {
        if (!validateForUse(id)) return null
        val peer = synchronized(lock) { records[id.value]?.peer } ?: return null
        return TlsOperation(id, peer, this)
    }

    /**
     * The check and the action are one step relative to Forget: both run inside [transaction] (the trust lock Forget holds). Only the DECISION is made under the lock: when it
     * fails, the session is ended AFTER the transaction returned, so no channel close, cancel or sink callback ever runs while the trust lock is held.
     */
    fun <T> runGuarded(id: TlsAttemptId, action: () -> T): T? {
        var result: T? = null
        var failed: Gate.Invalid? = null
        transaction {
            when (val gate = evaluate(id)) {
                Gate.Valid -> result = action()
                Gate.Unknown -> Unit
                is Gate.Invalid -> failed = gate
            }
        }
        failed?.let { finish(id.value, it.reason) }
        return result
    }

    // Forget and Reset identity

    override fun abort(deviceId: String) {
        val toEnd = mutableListOf<Long>()
        val toNotify = mutableListOf<(String?) -> Unit>()
        synchronized(lock) {
            for ((token, record) in records) {
                if (DeviceIds.same(record.peer ?: "", deviceId) || DeviceIds.same(record.expectedPeer ?: "", deviceId)) toEnd += token
                else if (record.state == TlsAttemptState.Connecting || record.state == TlsAttemptState.Authenticating) toNotify += record.cancel
            }
        }
        toEnd.forEach { finish(it, TlsEnd.ABORTED) }
        toNotify.forEach { cancel -> safely("revocation notice to a handshake") { cancel(deviceId) } }   // a handshake whose peer is not known yet reads the revocation itself, and is told
    }

    override fun abortAll() {
        val tokens = synchronized(lock) { records.keys.toList() }
        tokens.forEach { finish(it, TlsEnd.ABORTED) }
    }

    // the single place an attempt ends

    /** Ends an attempt or session for any reason (close, abort, the gate, the peer). */
    private fun finish(token: Long, reason: TlsEnd, closing: TlsAuthenticatedChannel? = null) = finishWith(token, TlsAttemptEnd.of(reason), closing, onlyUnregistered = false)

    /** Ends an attempt that never became a session; a registered session is left alone (a late or duplicate failure callback must not terminate it). */
    private fun finishUnregistered(token: Long, end: TlsAttemptEnd, closing: TlsAuthenticatedChannel? = null) = finishWith(token, end, closing, onlyUnregistered = true)

    /**
     * Idempotent: the first call moves the attempt to a terminal state and closes what it holds; later calls find nothing. The `ended` event is queued under the lock, in the
     * same step as the state change, and delivered by [drainEvents] afterwards. Each callback runs in its own try/catch and the event drain always runs.
     */
    private fun finishWith(token: Long, end: TlsAttemptEnd, closing: TlsAuthenticatedChannel?, onlyUnregistered: Boolean) {
        val effects = synchronized(lock) {
            if (onlyUnregistered && records[token]?.state == TlsAttemptState.Authenticated) emptyList() else finishLocked(token, end)
        }
        try { runEffects(effects) } finally {
            closing?.let { safely("close of a rejected channel") { it.close() } }
            drainEvents()
        }
    }

    /** The state change of [finishWith], under `lock`. The side effects are returned and run by the caller after the lock is released. */
    private fun finishLocked(token: Long, end: TlsAttemptEnd): List<() -> Unit> {
        val record = records.remove(token) ?: return emptyList()
        val wasRegistered = record.state == TlsAttemptState.Authenticated
        finished.addLast(Triple(token, if (wasRegistered) TlsAttemptState.Closed(end.end) else TlsAttemptState.Rejected(end.end), end))
        if (finished.size > 64) finished.removeFirst()
        record.peer?.let { DeviceIds.canonical(it) }?.let { if (winners[it] == token) winners.remove(it) }
        val effects = mutableListOf<() -> Unit>({ record.cancel(null) })
        val session = record.session
        if (session != null) {
            effects += { session.closeChannel() }
            events.addLast(Event.Ended(session, end.end))
        } else {
            record.channel?.let { channel -> effects += { channel.close() } }
            events.addLast(Event.AttemptEnded(TlsAttemptId(token), record.expectedPeer, end))
        }
        return effects
    }

    /** Runs every effect; one that throws does not stop the others. */
    private fun runEffects(effects: List<() -> Unit>) { effects.forEach { safely("cleanup effect", it) } }

    private fun safely(what: String, body: () -> Unit) {
        try { body() } catch (t: Throwable) { try { onInternalError(what, t) } catch (_: Throwable) { } }
    }

    /**
     * Delivers queued events in order, one at a time, never under `lock`. Exactly one thread drains at a time; a thread that finds a drain running returns, because the running
     * one delivers what was queued (it re-checks the queue under the lock before it stops, so no event is left behind). A sink that throws loses only its own event: the
     * exception is passed to [onInternalError] and the next event is delivered.
     */
    private fun drainEvents() {
        synchronized(lock) { if (draining) return; draining = true }
        try {
            while (true) {
                val delivery = nextDelivery() ?: return
                safely("sink callback", delivery)
            }
        } catch (t: Throwable) {
            synchronized(lock) { draining = false }     // never leave the queue stuck; what is still queued goes out on the next drain
            throw t
        }
    }

    /** The next delivery, decided under the lock (so a session that ended before its registration was published is skipped), or null with `draining` cleared when the queue is empty. */
    private fun nextDelivery(): (() -> Unit)? {
        synchronized(lock) {
            while (true) {
                val event = events.removeFirstOrNull()
                if (event == null) { draining = false; return null }
                when (event) {
                    is Event.Registered -> {
                        val record = records[event.session.id.value]
                        if (record == null || record.state != TlsAttemptState.Authenticated) { suppressed += event.session.id.value; continue }
                        return { sink?.sessionRegistered(event.session) }
                    }
                    is Event.Ended -> {
                        if (suppressed.remove(event.session.id.value)) continue
                        return { sink?.sessionEnded(event.session, event.reason) }
                    }
                    is Event.AttemptEnded -> return { sink?.attemptEnded(event.id, event.expectedPeer, event.end) }
                }
            }
        }
    }
}
