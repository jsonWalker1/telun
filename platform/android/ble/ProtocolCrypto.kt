package dev.telun.android

import java.math.BigInteger
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.PublicKey
import java.security.Signature
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPublicKeySpec
import java.util.Base64
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/**
 * The "pairing-v1" key schedule and confirmation proof, still the base of the BLE link handshake (BleTransport). The bytes
 * are fixed by `protocol/test-vectors/crypto-v1.properties`, which the Mac checks against the same file.
 */
internal object Crypto {
    /** What two devices derive from one ECDH exchange: the 32-byte session key and the six-digit code a person can compare. */
    class PairingMaterial(val code: String, val key: ByteArray)

    private const val KEY_LABEL = "bridgey-pairing-v1"
    private const val PROOF_LABEL = "bridgey-confirm-v1"
    private const val KEY_BYTES = 32
    private const val POINT_BYTES = 65

    fun generateKeyPair(): KeyPair {
        val generator = KeyPairGenerator.getInstance("EC")
        generator.initialize(ECGenParameterSpec("secp256r1"))
        return generator.generateKeyPair()
    }

    /** The public key as the base64 of its uncompressed X9.63 point (0x04, X, Y; 32 bytes each). */
    fun encodePublicKey(pair: KeyPair): String {
        val point = (pair.public as java.security.interfaces.ECPublicKey).w
        return Base64.getEncoder().encodeToString(byteArrayOf(0x04) + point.affineX.toFixedBytes(KEY_BYTES) + point.affineY.toFixedBytes(KEY_BYTES))
    }

    /** ECDH with the peer's key (base64 X9.63), then HKDF-SHA-256 salted with the hash of [sessionId]. */
    fun pairingMaterial(pair: KeyPair, remoteBase64: String, sessionId: String): PairingMaterial {
        val agreement = KeyAgreement.getInstance("ECDH")
        agreement.init(pair.private)
        agreement.doPhase(publicKey(Base64.getDecoder().decode(remoteBase64)), true)
        val salt = MessageDigest.getInstance("SHA-256").digest(sessionId.toByteArray())
        val key = hkdfSha256(agreement.generateSecret(), salt, KEY_LABEL.toByteArray(), KEY_BYTES)
        return PairingMaterial(shortCode(key), key)
    }

    /** The first four bytes of the key as a big-endian number, modulo a million, padded to six digits. */
    private fun shortCode(key: ByteArray): String {
        val number = key.take(4).fold(0L) { acc, byte -> (acc shl 8) or (byte.toLong() and 0xff) }
        return (number % 1_000_000).toString().padStart(6, '0')
    }

    /** HMAC-SHA-256 under [key] over the label and the three identifiers, NUL-separated; base64. */
    fun confirmationProof(key: ByteArray, sessionId: String, deviceId: String, identityKey: String): String =
        Base64.getEncoder().encodeToString(hmac(key, transcript(sessionId, deviceId, identityKey)))

    /** Constant-time check of a received proof; a proof that is not base64 never matches. */
    fun verifyConfirmationProof(key: ByteArray, sessionId: String, deviceId: String, identityKey: String, proof: String): Boolean {
        val received = runCatching { Base64.getDecoder().decode(proof) }.getOrNull() ?: return false
        return MessageDigest.isEqual(received, hmac(key, transcript(sessionId, deviceId, identityKey)))
    }

    /** An ECDSA (SHA-256) signature of [data] by the identity key, both base64; false for anything malformed. */
    fun verifySignature(identityKey: String, data: ByteArray, signature: String): Boolean = runCatching {
        val verifier = Signature.getInstance("SHA256withECDSA")
        verifier.initVerify(publicKey(Base64.getDecoder().decode(identityKey)))
        verifier.update(data)
        verifier.verify(Base64.getDecoder().decode(signature))
    }.getOrDefault(false)

    private fun transcript(sessionId: String, deviceId: String, identityKey: String): ByteArray =
        listOf(PROOF_LABEL, sessionId, deviceId, identityKey).joinToString("\u0000").toByteArray()

    private fun hmac(key: ByteArray, data: ByteArray): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key, "HmacSHA256"))
        return mac.doFinal(data)
    }

    /** RFC 5869: extract with [salt], then expand [info] into [length] bytes. */
    private fun hkdfSha256(secret: ByteArray, salt: ByteArray, info: ByteArray, length: Int): ByteArray {
        val pseudoRandomKey = hmac(salt, secret)
        var block = ByteArray(0)
        val output = java.io.ByteArrayOutputStream()
        var counter = 1
        while (output.size() < length) {
            block = hmac(pseudoRandomKey, block + info + byteArrayOf(counter.toByte()))
            output.write(block)
            counter++
        }
        return output.toByteArray().copyOf(length)
    }

    private fun publicKey(raw: ByteArray): PublicKey {
        require(raw.size == POINT_BYTES && raw[0] == 0x04.toByte()) { "not an uncompressed P-256 point" }
        val parameters = AlgorithmParameters.getInstance("EC").apply { init(ECGenParameterSpec("secp256r1")) }
            .getParameterSpec(ECParameterSpec::class.java)
        val point = ECPoint(BigInteger(1, raw.copyOfRange(1, 33)), BigInteger(1, raw.copyOfRange(33, 65)))
        val p = (parameters.curve.field as java.security.spec.ECFieldFp).p
        val x = point.affineX
        val y = point.affineY
        val onCurve = x < p && y < p &&
            y.pow(2).mod(p) == (x.pow(3) + parameters.curve.a * x + parameters.curve.b).mod(p)
        require(onCurve) { "point is not on P-256" }
        return KeyFactory.getInstance("EC").generatePublic(ECPublicKeySpec(point, parameters))
    }
}
