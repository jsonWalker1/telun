package dev.bridgey.android

import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyProperties
import android.util.Base64
import java.math.BigInteger
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.Signature
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec

// IDENTITY KEY BACKEND - how the private half of this phone's long-term identity is held. The
// handshake never sees the backend: it uses publicKey() (base64 X9.63 P-256) and sign() (DER
// SHA256withECDSA), unchanged, so the wire format, the pinned identity keys and every transcript
// stay exactly as they are. The Mac mirror is macos/.../IdentityKey.swift.

/** Where the private key lives, as Android Keystore reports it. Reported, never assumed. */
enum class IdentitySecurityLevel(val hardwareBacked: Boolean) {
    STRONGBOX(true),
    TRUSTED_ENVIRONMENT(true),
    /** Secure hardware of a kind Android does not name (API 31+ `SECURITY_LEVEL_UNKNOWN_SECURE`). */
    UNKNOWN_SECURE(true),
    SOFTWARE(false),
    /** Keystore could not say (not a claim of hardware). */
    UNKNOWN(false),
    ;

    companion object {
        /**
         * API 31+ reports [KeyInfo.getSecurityLevel] (`apiLevel`); older releases only
         * `isInsideSecureHardware`, which cannot tell StrongBox from the TEE.
         */
        fun of(apiLevel: Int?, insideSecureHardware: Boolean): IdentitySecurityLevel = when (apiLevel) {
            null -> if (insideSecureHardware) TRUSTED_ENVIRONMENT else SOFTWARE
            KeyProperties.SECURITY_LEVEL_STRONGBOX -> STRONGBOX
            KeyProperties.SECURITY_LEVEL_TRUSTED_ENVIRONMENT -> TRUSTED_ENVIRONMENT
            KeyProperties.SECURITY_LEVEL_UNKNOWN_SECURE -> UNKNOWN_SECURE
            KeyProperties.SECURITY_LEVEL_SOFTWARE -> SOFTWARE
            else -> UNKNOWN
        }
    }
}

/** The long-term identity key: a P-256 public key and ECDSA-SHA256 signing. */
interface TelunIdentityKey {
    /** Base64 X9.63 uncompressed public key (65 bytes). */
    fun publicKey(): String

    /** Base64 DER ECDSA-SHA256 signature. */
    fun sign(data: ByteArray): String

    fun securityLevel(): IdentitySecurityLevel

    /**
     * One non-interactive signing attempt for tls.auth: it never retries, never selects another key and returns what the caller may do next.
     * Android Keystore itself never shows a dialog: a key that needs the user throws `UserNotAuthenticatedException`, which is the refusal
     * reported as [IdentitySignOutcome.UserInteractionRequired]. The existing [sign] is unchanged.
     */
    fun signNonInteractive(data: ByteArray): IdentitySignOutcome = IdentitySigning.sign(this, data)
}

enum class IdentityTemporaryReason { KEYSTORE_LOCKED, HARDWARE_BUSY, NOT_YET_AVAILABLE }
enum class IdentityPermanentReason { KEY_MISSING, KEY_INVALIDATED, SIGNATURE_ERROR }

sealed interface IdentitySignOutcome {
    /** DER ECDSA-SHA256, the bytes [TelunIdentityKey.sign] returns as Base64. */
    class Signed(val der: ByteArray) : IdentitySignOutcome
    /** The key would need the user (screen lock, biometrics); the request was non-interactive and was refused. */
    object UserInteractionRequired : IdentitySignOutcome
    data class TemporarilyUnavailable(val reason: IdentityTemporaryReason) : IdentitySignOutcome
    data class PermanentFailure(val reason: IdentityPermanentReason) : IdentitySignOutcome
}

object IdentitySigning {
    /**
     * Evidence: `UserNotAuthenticatedException` from a Keystore key with an authentication window was OBSERVED on a Samsung S23 Ultra (key-window
     * spike). The other mappings follow the platform documentation and are NOT observed on a device: an unknown error is temporary, which the
     * reconnect planner bounds by its consecutive key-failure cap, so a misclassified permanent error costs a few attempts, never an endless loop.
     */
    fun classify(error: Throwable): IdentitySignOutcome = when (error) {
        // Both are InvalidKeyExceptions: the specific classes are checked first.
        is android.security.keystore.UserNotAuthenticatedException -> IdentitySignOutcome.UserInteractionRequired
        is android.security.keystore.KeyPermanentlyInvalidatedException -> IdentitySignOutcome.PermanentFailure(IdentityPermanentReason.KEY_INVALIDATED)
        is java.security.InvalidKeyException, is java.security.UnrecoverableKeyException -> IdentitySignOutcome.PermanentFailure(IdentityPermanentReason.KEY_INVALIDATED)
        // `store.getKey(alias, null) as PrivateKey` throws NullPointerException when the alias holds no key.
        is NullPointerException -> IdentitySignOutcome.PermanentFailure(IdentityPermanentReason.KEY_MISSING)
        else -> IdentitySignOutcome.TemporarilyUnavailable(IdentityTemporaryReason.HARDWARE_BUSY)
    }

    /** The single place that turns one signing attempt into an outcome. */
    fun sign(key: TelunIdentityKey, data: ByteArray): IdentitySignOutcome =
        try { IdentitySignOutcome.Signed(java.util.Base64.getDecoder().decode(key.sign(data))) } catch (e: Throwable) { classify(e) }
}

/** How this phone's identity starts, decided only from local state (never from anything a peer sends). */
internal enum class IdentityStart { LOAD, CREATE, LOST }

internal object IdentityLifecycle {
    /**
     * [keyPresent]: the Keystore alias exists. [hadIdentity]: this installation created or loaded an
     * identity before. A missing key on an installation that had one is a lost identity: no new key is
     * created silently under the old deviceId; that is the user's explicit Reset identity.
     */
    fun start(keyPresent: Boolean, hadIdentity: Boolean): IdentityStart = when {
        keyPresent -> IdentityStart.LOAD
        hadIdentity -> IdentityStart.LOST
        else -> IdentityStart.CREATE
    }
}

/**
 * The identity in Android Keystore. The private key is generated inside Keystore and never
 * leaves it (Keystore offers no export). On a device with a TEE, Keystore holds it there;
 * [securityLevel] says where it actually is. Keystore keys are never backed up, and
 * `allowBackup="false"` keeps the deviceId from being restored without its key.
 *
 * Generation is unchanged from the first release (same alias and parameters): an existing identity
 * keeps its key and its pins. StrongBox is deliberately not requested: an existing key cannot
 * move into it, and for a key that must sign on every reconnect while the phone is locked the TEE
 * is the more reliable home (see the hardware-backed identity review).
 */
class AndroidKeystoreIdentityKey private constructor(
    private val store: KeyStore,
    /** True when this instance generated the key instead of loading an existing one. */
    val created: Boolean,
) : TelunIdentityKey {
    private val alias = ALIAS

    override fun publicKey(): String =
        Base64.encodeToString(x963(store.getCertificate(alias).publicKey as ECPublicKey), Base64.NO_WRAP)

    override fun sign(data: ByteArray): String {
        val signer = Signature.getInstance("SHA256withECDSA")
        signer.initSign(store.getKey(alias, null) as PrivateKey)
        signer.update(data)
        return Base64.encodeToString(signer.sign(), Base64.NO_WRAP)
    }

    override fun securityLevel(): IdentitySecurityLevel = runCatching {
        val key = store.getKey(alias, null) as PrivateKey
        val info = KeyFactory.getInstance(key.algorithm, "AndroidKeyStore").getKeySpec(key, KeyInfo::class.java)
        @Suppress("DEPRECATION")
        IdentitySecurityLevel.of(
            apiLevel = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) info.securityLevel else null,
            insideSecureHardware = info.isInsideSecureHardware,
        )
    }.getOrDefault(IdentitySecurityLevel.UNKNOWN)

    companion object {
        private const val ALIAS = "bridgey.identity.p256.v1"

        /** The identity, or null when it is lost ([IdentityLifecycle]). */
        fun open(hadIdentity: Boolean): AndroidKeystoreIdentityKey? {
            val store = keyStore()
            return when (IdentityLifecycle.start(store.containsAlias(ALIAS), hadIdentity)) {
                IdentityStart.LOAD -> AndroidKeystoreIdentityKey(store, created = false)
                IdentityStart.CREATE -> generate(store)
                IdentityStart.LOST -> null
            }
        }

        /** Reset identity: the user's explicit choice after the key was lost. A new key in Keystore. */
        fun reset(): AndroidKeystoreIdentityKey {
            val store = keyStore()
            if (store.containsAlias(ALIAS)) store.deleteEntry(ALIAS)
            return generate(store)
        }

        private fun keyStore(): KeyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }

        private fun generate(store: KeyStore): AndroidKeystoreIdentityKey {
            // The parameters of the first release: an existing identity must stay valid next to a new one.
            val spec = KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_SIGN or KeyProperties.PURPOSE_VERIFY)
                .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
                .setDigests(KeyProperties.DIGEST_SHA256)
                .build()
            val generator = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, "AndroidKeyStore")
            generator.initialize(spec)
            generator.generateKeyPair()
            return AndroidKeystoreIdentityKey(store, created = true)
        }

        /** X9.63 uncompressed encoding: 0x04 ‖ X ‖ Y, each coordinate exactly 32 bytes. */
        fun x963(key: ECPublicKey): ByteArray = byteArrayOf(4) + key.w.affineX.toFixedBytes(32) + key.w.affineY.toFixedBytes(32)
    }
}

/** This non-negative number as exactly [width] big-endian bytes: [BigInteger.toByteArray] adds a sign byte or drops leading zeros. */
internal fun BigInteger.toFixedBytes(width: Int): ByteArray {
    val raw = toByteArray().let { if (it.size > width) it.copyOfRange(it.size - width, it.size) else it }
    return ByteArray(width - raw.size) + raw
}
