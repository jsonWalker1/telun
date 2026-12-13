package dev.bridgey.core.tlsauth

// interfaces.md section 5: failure classes and the reconnect decision. A bad signature never creates a permanent state;
// a permanent state follows only from facts the device itself holds.

enum class TransientReason { NETWORK, ACCEPTOR_CLOSED_SILENTLY, ACCEPTOR_BUDGET, KEY_TEMPORARILY_UNAVAILABLE,
    /** The pin or revocation store could not answer now (CR-2). Fail closed, but retry later: it is not a fact about the peer. Never counts as a key failure. */
    STORE_UNAVAILABLE }
enum class PermanentReason { NO_PIN, FORGOTTEN, REVOCATION_PENDING }

sealed interface TlsAuthFailure {
    data class Transient(val reason: TransientReason) : TlsAuthFailure
    /** A wrong signature, a protocol violation or no pin match at one address: block that address:port only. */
    data class EndpointRefused(val endpoint: Endpoint) : TlsAuthFailure
    /** USER_INTERACTION_REQUIRED: nothing to retry until the key state changes. */
    object KeyNeedsUserInteraction : TlsAuthFailure
    data class KeyFailed(val reason: PermanentKeyReason) : TlsAuthFailure
    data class Permanent(val reason: PermanentReason) : TlsAuthFailure
}

sealed interface ReconnectDecision {
    data class Retry(val afterSeconds: Double) : ReconnectDecision
    object Stop : ReconnectDecision
    object TryOtherEndpoint : ReconnectDecision
    object WaitForKeyStateChange : ReconnectDecision
}

fun interface JitterSource { fun nextUnit(): Double }   // a value in 0..1

interface ReconnectPlanner {
    fun next(failure: TlsAuthFailure, attempt: Int): ReconnectDecision
    /** Resets the key failure counter ONLY here: never on TCP connect, never on a transient failure. */
    fun authenticated(peer: String)
    /** Unlock, key reload, user action: re-arms a planner that stopped because of the key. */
    fun keyStateChanged()
}

class DefaultReconnectPlanner(private val clock: MonotonicClock, private val jitter: JitterSource, private val limits: TlsAuthLimits = TlsAuthLimits()) : ReconnectPlanner {
    private enum class KeyBlock { NONE, WAIT_FOR_KEY_STATE, STOPPED }
    private var consecutiveKeyFailures = 0
    /** The planner, not its callers, remembers that the key is blocked: results of attempts that were already in flight arrive late and must not resume retries. */
    private var keyBlock = KeyBlock.NONE
    private val blocked = HashMap<Endpoint, Double>()

    @Synchronized override fun next(failure: TlsAuthFailure, attempt: Int): ReconnectDecision = when (failure) {
        is TlsAuthFailure.Permanent -> ReconnectDecision.Stop
        TlsAuthFailure.KeyNeedsUserInteraction -> { keyBlock = KeyBlock.WAIT_FOR_KEY_STATE; ReconnectDecision.WaitForKeyStateChange }
        is TlsAuthFailure.KeyFailed -> { keyBlock = KeyBlock.STOPPED; ReconnectDecision.Stop }
        is TlsAuthFailure.EndpointRefused -> { blocked[failure.endpoint] = clock.nowSeconds() + limits.endpointBlockDurationSeconds; ReconnectDecision.TryOtherEndpoint }
        is TlsAuthFailure.Transient -> transient(failure.reason, attempt)
    }

    private fun transient(reason: TransientReason, attempt: Int): ReconnectDecision {
        if (reason == TransientReason.KEY_TEMPORARILY_UNAVAILABLE) {
            when (keyBlock) {
                KeyBlock.WAIT_FOR_KEY_STATE -> return ReconnectDecision.WaitForKeyStateChange   // a late result of an attempt that started before the block
                KeyBlock.STOPPED -> return ReconnectDecision.Stop
                KeyBlock.NONE -> {}
            }
            consecutiveKeyFailures += 1
            if (consecutiveKeyFailures >= limits.maxConsecutiveKeyFailures) { keyBlock = KeyBlock.STOPPED; return ReconnectDecision.Stop }   // no unbounded signing requests
        }
        val base = minOf(1L shl attempt.coerceIn(0, 30), 30L).toDouble()                          // the existing min(2^n, 30) s
        return ReconnectDecision.Retry(base + base * 0.25 * jitter.nextUnit().coerceIn(0.0, 1.0))
    }

    /** A successful tls.auth proves the key works. Duplicate calls change nothing. */
    @Synchronized override fun authenticated(peer: String) { consecutiveKeyFailures = 0; keyBlock = KeyBlock.NONE }
    /** Idempotent: any number of duplicate notifications re-arm the planner exactly once. */
    @Synchronized override fun keyStateChanged() { consecutiveKeyFailures = 0; keyBlock = KeyBlock.NONE }

    @Synchronized fun isBlocked(endpoint: Endpoint): Boolean {
        val until = blocked[endpoint] ?: return false
        if (clock.nowSeconds() >= until) { blocked.remove(endpoint); return false }
        return true
    }
}
