package dev.bridgey.android

import android.content.SharedPreferences
import java.util.Base64

// C2.4 (L1): the lifecycle of THIS device's identity as the TLS layer sees it. It exists so that "the identity is being replaced" is a state that registration, the use gate and
// the signer all read, instead of a sequence of steps that other threads can interleave with.
//
//                 beginRotation                 replace + verify + clear marker
//   ACTIVE ───────────────────────► ROTATING ──────────────────────────────────────► ACTIVE (epoch + 1, a NEW key)
//      ▲                               │  any failure: the old key may be gone, the new one is not proven
//      │ rotate (explicit)             ▼
//      └────────────────── RECOVERY_REQUIRED ◄── start without a key, or with an interrupted rotation that cannot be resolved
//
// Initial state: ACTIVE when this device has a key, RECOVERY_REQUIRED when it has none (the identity is lost: the only way out is the user's explicit Reset Identity, which is
// `rotate`). A failure NEVER goes back to ACTIVE with the old or an unproven identity, and nothing here creates a key on its own.
//
// LINEARIZATION POINTS (all inside `transaction`, which on Android is `trust.underLock`, the lock TLS registration and Forget use):
//  - begin: ACTIVE/RECOVERY_REQUIRED -> ROTATING. A registration is entirely before it (its session is closed by the abort that follows) or entirely after (it sees no live key).
//  - commit: ROTATING -> ACTIVE with a verified NEW key.
// While ROTATING (or RECOVERY_REQUIRED) `liveKeyIfActive()` is null: the registry rejects every registration and ends every session at its gate, and a signer built for an
// earlier epoch refuses to sign. The replacement itself (a Keystore operation) runs OUTSIDE the lock: it can be slow, and nothing can be authorized meanwhile.
//
// LOCK ORDER: trust lock -> (this lifecycle has no lock of its own: state is volatile and changes only inside `transaction`) -> registry lock. `rotate` holds no lock while it
// calls `abortSessions` and `replace`.
//
// RESTART: the marker is written BEFORE the replacement and removed after the new key was verified. A marker found at start means the rotation was interrupted: the identity is
// ACTIVE again only if a key exists and it is not the one recorded in the marker (the new key was created); otherwise RECOVERY_REQUIRED.

// C2.6 (K2): an identity READ has four outcomes and they are never conflated. Present (a valid P-256 key), Absent (the alias holds nothing: the identity is lost), Invalid (the key
// is permanently unusable or malformed) and Unavailable (the store could not answer NOW: a transient failure). Only Absent and Invalid are permanent. Unavailable moves the
// lifecycle to UNAVAILABLE, which is retryable (`refresh`) and blocks TLS meanwhile; an ACTIVE identity never leaves ACTIVE because one read failed. The public key of an
// ACTIVE identity is CACHED in the lifecycle (set when it was read or committed), so the use gate does not touch the Keystore on every send and receive. The cache cannot go
// stale through the application: the key changes only through `rotate`, which replaces the cache atomically with the state; `refresh` re-reads on demand and treats a key that
// changed behind the lifecycle's back as RECOVERY_REQUIRED.
//
//   UNAVAILABLE: a read failed transiently (no TLS meanwhile, `refresh` retries).  RECOVERY_REQUIRED: absent, invalid or failed rotation (the user's explicit Reset).

internal sealed interface IdentityRead {
    class Present(val publicKey: ByteArray) : IdentityRead
    object Absent : IdentityRead
    class Invalid(val reason: String) : IdentityRead
    class Unavailable(val cause: Throwable? = null) : IdentityRead
}

internal object IdentityReads {
    /** Reads [key]'s public key and classifies the outcome. A null key is the lost identity (Absent). */
    fun of(key: TelunIdentityKey?): IdentityRead {
        if (key == null) return IdentityRead.Absent
        val encoded = try { key.publicKey() } catch (t: Throwable) { return classify(t) }
        val bytes = TlsPublicKey.validatedX963(encoded) ?: return IdentityRead.Invalid("the public key is not a valid P-256 point")
        return IdentityRead.Present(bytes)
    }

    fun isTransient(t: Throwable): Boolean = classify(t) is IdentityRead.Unavailable

    /** NullPointerException: `getCertificate(alias)` returned null, the alias holds nothing. Key-invalidation and unrecoverable-key exceptions are permanent. Anything else is the store failing now. */
    fun classify(t: Throwable): IdentityRead = when (t) {
        is NullPointerException -> IdentityRead.Absent
        is android.security.keystore.KeyPermanentlyInvalidatedException, is java.security.UnrecoverableKeyException, is java.security.InvalidKeyException -> IdentityRead.Invalid(t.javaClass.simpleName)
        else -> IdentityRead.Unavailable(t)
    }
}

internal enum class TlsIdentityState { ACTIVE, ROTATING, UNAVAILABLE, RECOVERY_REQUIRED }

internal data class TlsIdentitySnapshot(val state: TlsIdentityState, val epoch: Long)

/** What the registry and the signer ask: whether this identity may authorize something now, and with which key. */
internal sealed interface TlsIdentityAuthorization {
    class Active(val key: ByteArray, val epoch: Long) : TlsIdentityAuthorization
    object Rotating : TlsIdentityAuthorization
    object Unavailable : TlsIdentityAuthorization
    object RecoveryRequired : TlsIdentityAuthorization
}

/**
 * The durable "a rotation is in progress" marker, with its states kept apart (C2.7, K15): None (no rotation is in progress), InProgress (the key being replaced, null when the
 * device had none) and Unreadable (the store failed or holds something that is not a marker). Unreadable is NEVER read as None or as "a different key".
 *
 * CRASH CONSISTENCY: the marker is written (commit) BEFORE the key is replaced and cleared (commit) AFTER the new key proved itself by a signing round-trip and BEFORE it is published
 * to the application. A crash anywhere leaves either no marker (nothing started, or everything finished), or a marker with the old key recorded: the next start resolves it to ACTIVE
 * only when a key exists and differs from the recorded one, and to RECOVERY_REQUIRED otherwise. Publication is in memory; the Keystore alias is the truth after a restart.
 */
internal interface TlsRotationStore {
    fun markerState(): MarkerState
    fun markRotating(oldPublicKey: ByteArray?): Boolean
    fun clearMarker(): Boolean

    sealed interface MarkerState {
        object None : MarkerState
        class InProgress(val oldPublicKey: ByteArray?) : MarkerState
        /** Persisted content that is not a marker: fail-closed. */
        object Unreadable : MarkerState
        /** A TEMPORARY failure to read the store: retryable, decides nothing (F1). */
        object Unavailable : MarkerState
    }
}

internal class PreferencesRotationStore(private val preferences: SharedPreferences) : TlsRotationStore {
    override fun markerState(): TlsRotationStore.MarkerState {
        val stored = try { preferences.getString(KEY, null) } catch (e: Exception) { return TlsRotationStore.MarkerState.Unavailable }   // an access failure says nothing about the content
        if (stored == null) return TlsRotationStore.MarkerState.None
        if (stored == NONE) return TlsRotationStore.MarkerState.InProgress(null)
        val old = try { Base64.getDecoder().decode(stored) } catch (e: IllegalArgumentException) { return TlsRotationStore.MarkerState.Unreadable }
        return if (old.isEmpty()) TlsRotationStore.MarkerState.Unreadable else TlsRotationStore.MarkerState.InProgress(old)
    }
    override fun markRotating(oldPublicKey: ByteArray?): Boolean =
        preferences.edit().putString(KEY, oldPublicKey?.let { Base64.getEncoder().encodeToString(it) } ?: NONE).commit()
    override fun clearMarker(): Boolean = preferences.edit().remove(KEY).commit()
    private companion object { const val KEY = "identity.rotation.old"; const val NONE = "-" }
}

/**
 * A new identity is not proven by "a key exists and it differs": it must sign a fresh random challenge and the signature must verify under the public key that is about to be
 * published.
 */
internal object IdentityProof {
    /** UNAVAILABLE: the signer could not run now (locked, busy, needs the user): retryable. FAILED: it ran and the signature does not verify, or the key is unusable. */
    enum class Outcome { PROVEN, UNAVAILABLE, FAILED }

    fun check(publicKey: ByteArray, sign: (ByteArray) -> IdentitySignOutcome): Outcome {
        val challenge = ByteArray(32).also { java.security.SecureRandom().nextBytes(it) }
        // An exception from the signer is classified like an identity read (C2.8, F6): a transient keystore error is retryable, only a permanent one fails the proof.
        val outcome = try { sign(challenge) } catch (t: Throwable) { return if (IdentityReads.isTransient(t)) Outcome.UNAVAILABLE else Outcome.FAILED }
        return when (outcome) {
            is IdentitySignOutcome.Signed -> if (verifies(publicKey, challenge, outcome.der)) Outcome.PROVEN else Outcome.FAILED
            is IdentitySignOutcome.UserInteractionRequired, is IdentitySignOutcome.TemporarilyUnavailable -> Outcome.UNAVAILABLE
            is IdentitySignOutcome.PermanentFailure -> Outcome.FAILED
        }
    }

    fun roundTrip(publicKey: ByteArray, sign: (ByteArray) -> IdentitySignOutcome): Boolean = check(publicKey, sign) == Outcome.PROVEN

    private fun verifies(publicKey: ByteArray, challenge: ByteArray, der: ByteArray): Boolean = runCatching {
        val params = java.security.AlgorithmParameters.getInstance("EC").apply { init(java.security.spec.ECGenParameterSpec("secp256r1")) }.getParameterSpec(java.security.spec.ECParameterSpec::class.java)
        val point = java.security.spec.ECPoint(java.math.BigInteger(1, publicKey.copyOfRange(1, 33)), java.math.BigInteger(1, publicKey.copyOfRange(33, 65)))
        val key = java.security.KeyFactory.getInstance("EC").generatePublic(java.security.spec.ECPublicKeySpec(point, params))
        java.security.Signature.getInstance("SHA256withECDSA").apply { initVerify(key); update(challenge) }.verify(der)
    }.getOrDefault(false)
}

internal class TlsIdentityLifecycle(
    /** One read of this device's identity NOW. Called at construction, from [refresh], never from the use gate. */
    private val read: () -> IdentityRead,
    /** Production: `{ body -> trust.underLock { body() } }`, the lock TLS registration and Forget use. */
    private val transaction: (() -> Unit) -> Unit,
    private val store: TlsRotationStore?,
    /** The proof that a key found after an interrupted rotation really works. Without it an interrupted rotation can never resolve to ACTIVE (F6). */
    private val prove: ((ByteArray) -> IdentityProof.Outcome)? = null,
    /** Diagnostics for exceptions that were contained (a failing callback must not strand the lifecycle). */
    private val onInternalError: (String, Throwable) -> Unit = { _, _ -> },
) {
    enum class Result { COMPLETED, ALREADY_ROTATING, NOT_STARTED, FAILED }

    private class Cell(val snapshot: TlsIdentitySnapshot, val key: ByteArray?)
    @Volatile private var cell: Cell

    init { cell = resolve(read(), epoch = 1) }

    /** The state after a read, when nothing is being rotated. A marker means an interrupted rotation: resolved only when the evidence is unambiguous. */
    private fun resolve(r: IdentityRead, epoch: Long): Cell {
        val marker = try { store?.markerState() ?: TlsRotationStore.MarkerState.None } catch (t: Throwable) { onInternalError("rotation marker could not be read", t); TlsRotationStore.MarkerState.Unavailable }
        return when (r) {
            is IdentityRead.Present -> when (marker) {
                TlsRotationStore.MarkerState.None -> Cell(TlsIdentitySnapshot(TlsIdentityState.ACTIVE, epoch), r.publicKey)
                TlsRotationStore.MarkerState.Unreadable -> Cell(TlsIdentitySnapshot(TlsIdentityState.RECOVERY_REQUIRED, epoch), null)       // corrupt content: ambiguous, never inferred
                TlsRotationStore.MarkerState.Unavailable -> Cell(TlsIdentitySnapshot(TlsIdentityState.UNAVAILABLE, epoch), null)              // the store could not be read now: retry
                is TlsRotationStore.MarkerState.InProgress -> resolveInterrupted(marker, r.publicKey, epoch)
            }
            is IdentityRead.Unavailable -> Cell(TlsIdentitySnapshot(TlsIdentityState.UNAVAILABLE, epoch), null)       // retryable: nothing is decided
            is IdentityRead.Absent, is IdentityRead.Invalid -> Cell(TlsIdentitySnapshot(TlsIdentityState.RECOVERY_REQUIRED, epoch), null)
        }
    }

    /**
     * An interrupted or unconfirmed rotation. A different key is only a candidate: it becomes ACTIVE after a fresh signing proof, and the marker is cleared only after that. A key
     * equal to the recorded old one proves nothing; a missing proof callback never infers success.
     */
    private fun resolveInterrupted(marker: TlsRotationStore.MarkerState.InProgress, key: ByteArray, epoch: Long): Cell {
        fun state(s: TlsIdentityState, k: ByteArray? = null) = Cell(TlsIdentitySnapshot(s, epoch), k)
        if (marker.oldPublicKey != null && key.contentEquals(marker.oldPublicKey)) return state(TlsIdentityState.RECOVERY_REQUIRED)
        val proof = prove ?: return state(TlsIdentityState.RECOVERY_REQUIRED)
        return when (try { proof(key) } catch (t: Throwable) { onInternalError("proof after an interrupted rotation failed", t); IdentityProof.Outcome.FAILED }) {
            IdentityProof.Outcome.FAILED -> state(TlsIdentityState.RECOVERY_REQUIRED)
            IdentityProof.Outcome.UNAVAILABLE -> state(TlsIdentityState.UNAVAILABLE)
            IdentityProof.Outcome.PROVEN -> if (store!!.clearMarker()) state(TlsIdentityState.ACTIVE, key) else state(TlsIdentityState.UNAVAILABLE)   // proven, marker not cleared: retry (the proof repeats)
        }
    }

    fun snapshot(): TlsIdentitySnapshot = cell.snapshot

    fun authorization(): TlsIdentityAuthorization {
        val c = cell
        return when (c.snapshot.state) {
            TlsIdentityState.ACTIVE -> TlsIdentityAuthorization.Active(c.key!!, c.snapshot.epoch)
            TlsIdentityState.ROTATING -> TlsIdentityAuthorization.Rotating
            TlsIdentityState.UNAVAILABLE -> TlsIdentityAuthorization.Unavailable
            TlsIdentityState.RECOVERY_REQUIRED -> TlsIdentityAuthorization.RecoveryRequired
        }
    }

    /** The cached public key while ACTIVE, else null. No Keystore access. */
    fun liveKeyIfActive(): ByteArray? = (authorization() as? TlsIdentityAuthorization.Active)?.key

    /**
     * Re-reads the identity. UNAVAILABLE is retried (a successful read makes it ACTIVE, a permanent one RECOVERY_REQUIRED); an ACTIVE identity stays ACTIVE through a failed
     * read, and a key that changed behind the lifecycle's back (not through [rotate]) ends it in RECOVERY_REQUIRED. Never runs during a rotation.
     */
    fun refresh(): TlsIdentityState {
        // N3 (C2.9): the read happens OUTSIDE the transaction (a Keystore read must not hold the trust lock), so a rotation can run completely between the read and the
        // transaction. Every state change bumps the epoch; a read taken at another epoch is STALE and is never applied (it could otherwise force a good new identity back to
        // RECOVERY_REQUIRED, or resolve UNAVAILABLE to an old key). Under ROTATING or RECOVERY_REQUIRED nothing is read at all: only an explicit rotation leaves them.
        val before = cell.snapshot
        if (before.state == TlsIdentityState.ROTATING || before.state == TlsIdentityState.RECOVERY_REQUIRED) return before.state
        val fresh = read()
        transaction {
            val c = cell
            if (c.snapshot.epoch != before.epoch) return@transaction                     // stale: something newer happened while the identity was read
            when (c.snapshot.state) {
                TlsIdentityState.ROTATING -> Unit
                TlsIdentityState.ACTIVE -> when (fresh) {
                    is IdentityRead.Present -> if (!fresh.publicKey.contentEquals(c.key)) cell = Cell(TlsIdentitySnapshot(TlsIdentityState.RECOVERY_REQUIRED, c.snapshot.epoch + 1), null)
                    is IdentityRead.Unavailable -> Unit
                    else -> cell = Cell(TlsIdentitySnapshot(TlsIdentityState.RECOVERY_REQUIRED, c.snapshot.epoch + 1), null)
                }
                // The signing proof of an interrupted rotation (resolve) runs here, under the trust lock: it calls only the Keystore, which never takes this app's locks (no cycle), but a slow
                // Keystore delays Forget and registration for its duration. Marker reads and clears must stay serialized with rotate's, so they are not moved out of the lock.
                TlsIdentityState.UNAVAILABLE -> cell = resolve(fresh, c.snapshot.epoch + 1)
                TlsIdentityState.RECOVERY_REQUIRED -> Unit                                   // only an explicit rotation leaves it
            }
        }
        return cell.snapshot.state
    }

    /**
     * The whole rotation. [abortSessions] ends every TLS handshake and session (it runs right after the state flipped, so nothing new can start). [replace] performs the
     * replacement and returns the READ of the new identity; nothing is published before it is verified. [publish] runs inside the commit, under the trust transaction, with the
     * verified new key, and is the ONLY place the application starts using it. Any failure or exception ends in RECOVERY_REQUIRED, never back in ACTIVE and never stuck in
     * ROTATING. A second request returns ALREADY_ROTATING and calls nothing.
     */
    fun rotate(abortSessions: () -> Unit, replace: () -> IdentityRead, prove: (ByteArray) -> Boolean, publish: (ByteArray) -> Unit = {}): Result {
        var already = false; var started = false; var oldKey: ByteArray? = null
        try {
            transaction {
                val c = cell
                if (c.snapshot.state == TlsIdentityState.ROTATING) { already = true; return@transaction }
                oldKey = c.key
                if (store != null && !store.markRotating(oldKey)) return@transaction              // the intent could not be recorded: nothing changed
                cell = Cell(TlsIdentitySnapshot(TlsIdentityState.ROTATING, c.snapshot.epoch + 1), null)
                started = true
            }
        } catch (t: Throwable) { onInternalError("rotation could not start", t); return Result.NOT_STARTED }
        if (already) return Result.ALREADY_ROTATING
        if (!started) return Result.NOT_STARTED
        return try {
            try { abortSessions() } catch (t: Throwable) { onInternalError("abortSessions failed during rotation", t) }   // nothing new can start anyway: the state blocks it
            val replaced = try { replace() } catch (t: Throwable) { onInternalError("identity replacement failed", t); IdentityRead.Unavailable(t) }
            val newKey = (replaced as? IdentityRead.Present)?.publicKey
            val verified = newKey != null && (oldKey == null || !newKey.contentEquals(oldKey)) && try { prove(newKey) } catch (t: Throwable) { onInternalError("proof of the new identity failed", t); false }
            if (!verified) { fail(); return Result.FAILED }                                 // the old key may be gone, the new one is not proven
            if (store != null && !store.clearMarker()) { fail(); return Result.FAILED }     // the marker stays: a restart resolves it (the key differs from the recorded one)
            var committed = false
            transaction {
                publish(newKey)
                cell = Cell(TlsIdentitySnapshot(TlsIdentityState.ACTIVE, cell.snapshot.epoch + 1), newKey)
                committed = true
            }
            if (committed) Result.COMPLETED else { fail(); Result.FAILED }
        } catch (t: Throwable) {
            onInternalError("rotation ended by an exception", t)
            fail()
            Result.FAILED
        }
    }

    /** TEST ONLY: a rotation whose new key is accepted as proven (the production [rotate] requires the signing round-trip). */
    @TestOnlyTlsApi
    fun rotateUnproven(abortSessions: () -> Unit, replace: () -> IdentityRead, publish: (ByteArray) -> Unit = {}): Result = rotate(abortSessions, replace, { true }, publish)

    private fun fail() {
        try { transaction { cell = Cell(TlsIdentitySnapshot(TlsIdentityState.RECOVERY_REQUIRED, cell.snapshot.epoch + 1), null) } }
        catch (t: Throwable) { onInternalError("could not record the failure", t); cell = Cell(TlsIdentitySnapshot(TlsIdentityState.RECOVERY_REQUIRED, cell.snapshot.epoch + 1), null) }
    }
}
