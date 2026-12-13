package dev.bridgey.android

import dev.bridgey.core.tlsauth.IdentitySigner
import dev.bridgey.core.tlsauth.PermanentKeyReason
import dev.bridgey.core.tlsauth.PinDirectory
import dev.bridgey.core.tlsauth.PinLookup
import dev.bridgey.core.tlsauth.PinnedPeer
import dev.bridgey.core.tlsauth.RevocationStatus
import dev.bridgey.core.tlsauth.RevocationView
import dev.bridgey.core.tlsauth.SignInteraction
import dev.bridgey.core.tlsauth.SignOutcome
import dev.bridgey.core.tlsauth.TemporaryKeyReason
import java.math.BigInteger
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.PublicKey
import java.security.Signature
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPublicKeySpec

// C2.1: the three ports of the TLS authentication core (docs/architecture/security/tls13/interfaces.md section 2) over the EXISTING trust and identity types.
// Nothing here stores, caches or decides: each call reads the registry, the ledger or the key again, so the answer is the state of NOW.
//
// Threading: no lock and no executor is added. AndroidTrustRegistry and RevocationLedger read SharedPreferences, which is thread-safe, and Forget holds
// TrustTransactions' lock while it runs; these adapters never take that lock, so they cannot deadlock with it and cannot change the order of Forget's steps.
//
// NOT solved here (the registration gate of a later C2 step): a pin or a revocation read at one decision point says nothing about the next one. The core re-reads
// at every decision point; the window between a finished `tls.auth` and the registration of the session, and between that registration and a Forget, is closed
// by the registry (under TrustTransactions.underLock), not by these adapters.

/** The one place that turns a stored identity key into the bytes the core compares and verifies with. */
internal object TlsPublicKey {
    private val P = BigInteger("ffffffff00000001000000000000000000000000ffffffffffffffffffffffff", 16)
    private val B = BigInteger("5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b", 16)

    /**
     * [base64] is the form AndroidTrustRegistry and TelunIdentityKey store (Base64 of an X9.63 point). Strict: only the canonical encoding is accepted (no whitespace,
     * no missing padding, no stray characters), the point must be an uncompressed P-256 point (65 bytes, 0x04) and must lie on the curve (y^2 = x^3 - 3x + b mod p,
     * coordinates below p), checked here so the answer does not depend on the security provider. Anything else is null; nothing is repaired or guessed.
     */
    fun validatedX963(base64: String): ByteArray? {
        val bytes = try { java.util.Base64.getDecoder().decode(base64) } catch (e: IllegalArgumentException) { return null }
        if (java.util.Base64.getEncoder().encodeToString(bytes) != base64) return null
        if (bytes.size != 65 || bytes[0] != 4.toByte()) return null
        val x = BigInteger(1, bytes.copyOfRange(1, 33))
        val y = BigInteger(1, bytes.copyOfRange(33, 65))
        if (x >= P || y >= P) return null
        val right = (x.pow(3) - x.multiply(BigInteger.valueOf(3)) + B).mod(P)
        return if (y.multiply(y).mod(P) == right) bytes else null
    }
}

/**
 * PinDirectory over AndroidTrustRegistry. Null when the device is not pinned under EXACTLY this id (the preferences key is a spelling; another spelling of the same
 * UUID is not found), when its Forget is pending (AndroidTrustRegistry.identityKey hides the pin of a device in the ledger), or when the stored key is not a valid
 * P-256 point.
 */
internal class TlsPinDirectory(private val trust: AndroidTrustRegistry, private val ledger: RevocationLedger) : PinDirectory {
    override val reportsStoreUnavailability: Boolean get() = true

    /**
     * CR-2. `Unavailable` only when the ledger could not be READ (`Unknown(lost = false)`): that hides every pin, and says nothing about this device. `Unknown(lost = true)` is
     * evidence of a lost or damaged ledger and keeps its recovery semantics (no pin, the revocation view answers Pending). The ledger is consulted only when the pin came back
     * empty, so a pin that was read stays a read pin.
     */
    override fun lookup(deviceId: String): PinLookup {
        val stored = trust.identityKey(deviceId)
        if (stored == null) {
            val state = ledger.state()
            return if (state is RevocationLedger.LedgerState.Unknown && !state.lost) PinLookup.Unavailable else PinLookup.Absent
        }
        val key = TlsPublicKey.validatedX963(stored) ?: return PinLookup.Absent
        return PinLookup.Pinned(PinnedPeer(deviceId, key))
    }

    override fun pinnedPeer(deviceId: String): PinnedPeer? = (lookup(deviceId) as? PinLookup.Pinned)?.peer
}

/**
 * RevocationView over the durable ledger: read on every call, matched by UUID value as Forget records it. A device with an entry is pending, the entry is removed
 * only after Forget verified every store. A ledger that is UNKNOWN (its file was lost, see RevocationLedger) answers `isPending` with true for EVERY device: nothing is
 * trusted until the explicit recovery ran. What Android still cannot detect is a ledger file that was lost BEFORE the sentinel existed, or a restore of an old copy from outside
 * the app (`allowBackup="false"`).
 */
internal class TlsRevocationView(private val ledger: RevocationLedger) : RevocationView {
    override val reportsStoreUnavailability: Boolean get() = true

    /** CR-2: a ledger that could not be READ (`Unknown(lost = false)`) is Unavailable (transient); a ledger known to be lost or damaged is Pending (recovery is required). */
    override fun status(deviceId: String): RevocationStatus = when (val state = ledger.state()) {
        is RevocationLedger.LedgerState.Known -> if (state.pending.any { sameDevice(it, deviceId) }) RevocationStatus.Pending else RevocationStatus.Clear
        is RevocationLedger.LedgerState.Unknown -> if (state.lost) RevocationStatus.Pending else RevocationStatus.Unavailable
    }

    /** For callers that need a Boolean (never the core): Unavailable counts as pending, i.e. it fails closed. */
    override fun isRevocationPending(deviceId: String): Boolean = status(deviceId) != RevocationStatus.Clear
}

/**
 * IdentitySigner over TelunIdentityKey.signNonInteractive: one attempt per call, never a dialog, never another key, no export of the private key.
 *
 * IDENTITY CONSISTENCY (S5): the signer is an immutable snapshot of ONE public key. Every signature is verified with that key before it is returned; a signature that does
 * not verify (the live identity was replaced by Reset identity after this signer was built; the alias is the same, so the old key object signs with the new key) is
 * `PermanentFailure(KEY_INVALIDATED)` and is never handed to the protocol. So this environment can never advertise one key and sign with another. A new signer, and a new
 * TlsAuthEnvironment, are built after the identity changes.
 *
 * `SignInteraction.ALLOWED` cannot be honoured: no existing API signs interactively for tls.auth. It is refused WITHOUT touching the key (never converted to a
 * non-interactive signature) and reported as `UserInteractionRequired`. The core never asks for it today (Machines.kt requests FORBIDDEN only).
 */
internal class TlsIdentitySigner private constructor(
    override val publicKey: ByteArray,
    private val verifier: PublicKey,
    private val signNonInteractive: (ByteArray) -> IdentitySignOutcome,
    /** The identity lifecycle this signer belongs to (mandatory, C2.6 K4) and the state/epoch it was built in. */
    private val lifecycle: TlsIdentityLifecycle,
    private val epoch: TlsIdentitySnapshot,
) : IdentitySigner {
    override fun sign(message: ByteArray, interaction: SignInteraction): SignOutcome {
        if (interaction != SignInteraction.FORBIDDEN) return SignOutcome.UserInteractionRequired
        notAuthorized()?.let { return it }                       // a rotation started (or finished): no new signature with this identity
        val outcome = map(signNonInteractive(message))
        if (outcome !is SignOutcome.Signed) return outcome
        // A signature made while the identity changed is discarded: the check runs AFTER signing too.
        notAuthorized()?.let { return it }
        return if (verifies(message, outcome.der)) outcome else SignOutcome.PermanentFailure(PermanentKeyReason.KEY_INVALIDATED)
    }

    /** null while this signer's identity is the ACTIVE one of its epoch. ROTATING and UNAVAILABLE are temporary refusals; anything else is permanent for this signer (a new one is built). */
    private fun notAuthorized(): SignOutcome? {
        val now = lifecycle.snapshot()
        if (now == epoch) return null
        return if (now.state == TlsIdentityState.ROTATING || now.state == TlsIdentityState.UNAVAILABLE) SignOutcome.TemporarilyUnavailable(TemporaryKeyReason.NOT_YET_AVAILABLE)
        else SignOutcome.PermanentFailure(PermanentKeyReason.KEY_INVALIDATED)
    }

    private fun verifies(message: ByteArray, der: ByteArray): Boolean = runCatching {
        Signature.getInstance("SHA256withECDSA").apply { initVerify(verifier); update(message) }.verify(der)
    }.getOrDefault(false)

    companion object {
        /**
         * The production factory. The public key this signer advertises, verifies with and is bound to comes from the LIFECYCLE (one snapshot of the identity), never from a
         * separate read of [key]: so the signer cannot advertise one key and sign with another, and it cannot exist without a lifecycle. Null unless the identity is ACTIVE.
         */
        fun create(lifecycle: TlsIdentityLifecycle, key: TelunIdentityKey): TlsIdentitySigner? {
            val active = lifecycle.authorization() as? TlsIdentityAuthorization.Active ?: return null
            return build(active.key, lifecycle, TlsIdentitySnapshot(TlsIdentityState.ACTIVE, active.epoch)) { key.signNonInteractive(it) }
        }

        /** TEST ONLY: a signer over a given public key, with a lifecycle that never rotates unless one is passed. Production code must not use it (a test scans for it). */
        @TestOnlyTlsApi
        internal fun createForTest(publicKeyBase64: String?, lifecycle: TlsIdentityLifecycle? = null, signNonInteractive: (ByteArray) -> IdentitySignOutcome): TlsIdentitySigner? {
            val bytes = publicKeyBase64?.let(TlsPublicKey::validatedX963) ?: return null
            val lc = lifecycle ?: TlsIdentityLifecycle({ IdentityRead.Present(bytes) }, { it() }, null)
            val active = lc.authorization() as? TlsIdentityAuthorization.Active ?: return null
            return build(bytes, lc, TlsIdentitySnapshot(TlsIdentityState.ACTIVE, active.epoch), signNonInteractive)
        }

        private fun build(bytes: ByteArray, lifecycle: TlsIdentityLifecycle, epoch: TlsIdentitySnapshot, signNonInteractive: (ByteArray) -> IdentitySignOutcome): TlsIdentitySigner? {
            val verifier = runCatching {
                val params = AlgorithmParameters.getInstance("EC").apply { init(ECGenParameterSpec("secp256r1")) }.getParameterSpec(ECParameterSpec::class.java)
                val point = ECPoint(BigInteger(1, bytes.copyOfRange(1, 33)), BigInteger(1, bytes.copyOfRange(33, 65)))
                KeyFactory.getInstance("EC").generatePublic(ECPublicKeySpec(point, params))
            }.getOrNull() ?: return null
            return TlsIdentitySigner(bytes, verifier, signNonInteractive, lifecycle, epoch)
        }

        internal fun map(outcome: IdentitySignOutcome): SignOutcome = when (outcome) {
            is IdentitySignOutcome.Signed -> SignOutcome.Signed(outcome.der)
            IdentitySignOutcome.UserInteractionRequired -> SignOutcome.UserInteractionRequired
            is IdentitySignOutcome.TemporarilyUnavailable -> SignOutcome.TemporarilyUnavailable(
                when (outcome.reason) {
                    IdentityTemporaryReason.KEYSTORE_LOCKED -> TemporaryKeyReason.KEY_STORE_LOCKED
                    IdentityTemporaryReason.HARDWARE_BUSY -> TemporaryKeyReason.HARDWARE_BUSY
                    IdentityTemporaryReason.NOT_YET_AVAILABLE -> TemporaryKeyReason.NOT_YET_AVAILABLE
                },
            )
            is IdentitySignOutcome.PermanentFailure -> SignOutcome.PermanentFailure(
                when (outcome.reason) {
                    IdentityPermanentReason.KEY_MISSING -> PermanentKeyReason.KEY_MISSING
                    IdentityPermanentReason.KEY_INVALIDATED -> PermanentKeyReason.KEY_INVALIDATED
                    IdentityPermanentReason.SIGNATURE_ERROR -> PermanentKeyReason.SIGNATURE_ERROR
                },
            )
        }
    }
}
