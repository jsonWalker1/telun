package dev.bridgey.core.tlsauth

// Ports: everything the core needs from the outside. Adapters implement them; the core has no sockets, timers, clocks or key stores of its own.

fun interface MonotonicClock { fun nowSeconds(): Double }

interface TimerHandle { fun cancel() }
fun interface TimerPort { fun schedule(afterSeconds: Double, fire: () -> Unit): TimerHandle }

/** Decrypted TLS bytes of one connection. `onClosed` covers EOF, close_notify, half-close and errors. */
interface ByteStream {
    fun write(bytes: ByteArray)
    fun close()
    var onBytes: ((ByteArray) -> Unit)?
    var onClosed: (() -> Unit)?
}

/** `identityKey` is the pinned identity public key as an uncompressed X9.63 point. */
class PinnedPeer(val deviceId: String, val identityKey: ByteArray) {
    override fun equals(other: Any?) = other is PinnedPeer && other.deviceId == deviceId && other.identityKey.contentEquals(identityKey)
    override fun hashCode() = deviceId.hashCode() * 31 + identityKey.contentHashCode()
}

/** The answer of a pin lookup. [Unavailable] means the store could not answer NOW (a timeout, an unreadable file): it is NOT evidence that the device is not pinned. */
sealed interface PinLookup {
    class Pinned(val peer: PinnedPeer) : PinLookup
    /** The store answered: the device is not pinned (or is blocked, or its stored key is invalid). A fact the device itself holds. */
    object Absent : PinLookup
    object Unavailable : PinLookup
}

/** The answer of a revocation read. [Unavailable] is a transient read problem; [Pending] is a recorded Forget (or a ledger that is known to be lost); [Clear] only after a successful read. */
enum class RevocationStatus { Clear, Pending, Unavailable }

/**
 * Byte-exact lookup; null when the device is not pinned or is blocked.
 *
 * COMPATIBILITY (CR-2): [lookup] is what the core calls. Its DEFAULT derives it from [pinnedPeer], which can only say Pinned or Absent: it can NEVER report Unavailable, so a
 * storage problem would be taken for an absent pin (a permanent failure). The default exists for test doubles only. A PRODUCTION adapter MUST override [lookup] and
 * [reportsStoreUnavailability] (true); the adapters' tests assert it.
 */
fun interface PinDirectory {
    fun pinnedPeer(deviceId: String): PinnedPeer?
    fun lookup(deviceId: String): PinLookup = pinnedPeer(deviceId)?.let { PinLookup.Pinned(it) } ?: PinLookup.Absent
    val reportsStoreUnavailability: Boolean get() = false
}

/**
 * Durable Forget: read at every decision point, never cached.
 *
 * COMPATIBILITY (CR-2): [status] is what the core calls. Its DEFAULT derives it from [isRevocationPending] (Pending or Clear only, never Unavailable): for test doubles only.
 * A PRODUCTION adapter MUST override [status] and [reportsStoreUnavailability] (true).
 */
fun interface RevocationView {
    fun isRevocationPending(deviceId: String): Boolean
    fun status(deviceId: String): RevocationStatus = if (isRevocationPending(deviceId)) RevocationStatus.Pending else RevocationStatus.Clear
    val reportsStoreUnavailability: Boolean get() = false
}

enum class SignInteraction { FORBIDDEN, ALLOWED }
enum class TemporaryKeyReason { KEY_STORE_LOCKED, HARDWARE_BUSY, NOT_YET_AVAILABLE }
enum class PermanentKeyReason { KEY_MISSING, KEY_INVALIDATED, SIGNATURE_ERROR }

sealed interface SignOutcome {
    class Signed(val der: ByteArray) : SignOutcome {
        override fun equals(other: Any?) = other is Signed && other.der.contentEquals(der)
        override fun hashCode() = der.contentHashCode()
        override fun toString() = "Signed"
    }
    /** USER_INTERACTION_REQUIRED: refused because the key would need the user and the request was non-interactive. */
    object UserInteractionRequired : SignOutcome
    data class TemporarilyUnavailable(val reason: TemporaryKeyReason) : SignOutcome
    data class PermanentFailure(val reason: PermanentKeyReason) : SignOutcome
}

/** One signing attempt per call; never loops, never falls back to another key. */
interface IdentitySigner {
    /** The identity public key as an uncompressed X9.63 point. */
    val publicKey: ByteArray
    fun sign(message: ByteArray, interaction: SignInteraction): SignOutcome
}
