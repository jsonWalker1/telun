package dev.bridgey.android

import java.math.BigInteger
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.Signature
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPublicKeySpec
import java.util.Base64

// The QR payload of docs/QR_PAIRING_V1.md §3.2 (`bridgey://pair?v=1&…`) that the phone scans, and the point, signature, UUID and
// base64 checks pair-v1 uses. Since TLS step 5 the pairing itself is pair-v1 over TLS (docs/architecture/security/tls13/pairing-tls.md);
// the QR v1 handshake, its key schedule and the qrpair.* messages are gone. The payload bytes are still pinned by
// protocol/test-vectors/qr-pairing-v1.json. The Mac mirror is QrPairingV1.swift.

internal object QrPairingV1 {
    // region §3.2 QR payload

    class Payload(
        /** Pairing attempt id (16 bytes): a lookup handle, not a secret. */
        val pid: ByteArray,
        /** One-time pairing secret `ps` (32 bytes): key material only, never logged or shown. */
        val secret: ByteArray,
        /** The 16 bytes of the Mac's deviceId UUID (`mid`). */
        val macId: ByteArray,
        /** SHA-256 of the Mac's identity key, X9.63 uncompressed (`mfp`). */
        val macFingerprint: ByteArray,
    ) {
        val uri: String
            get() = "bridgey://pair?v=1&p=${base64Url(pid)}&s=${base64Url(secret)}&m=${base64Url(macId)}&f=${base64Url(macFingerprint)}"
    }

    sealed interface ScanResult {
        class Code(val payload: Payload) : ScanResult
        /** Anything that is not exactly this grammar: "Not a Bridgey pairing code". */
        data object NotBridgey : ScanResult
        /** A Bridgey pairing code of another version: "Update Bridgey on this phone". */
        data object NewerVersion : ScanResult
    }

    /**
     * The exact grammar of §3.2 on the raw scanned string: no URI library, no percent-decoding, fixed key
     * order, canonical unpadded base64url of exact sizes (L8).
     */
    fun scan(raw: String): ScanResult {
        val prefix = "bridgey://pair?v="
        if (!raw.startsWith(prefix)) return ScanResult.NotBridgey
        val rest = raw.substring(prefix.length)
        if (!rest.startsWith("1&")) {
            // Same prefix, another version number: a newer Bridgey made this code.
            val digits = rest.takeWhile { it in '0'..'9' }
            return if (digits.isNotEmpty() && rest.drop(digits.length).startsWith("&")) ScanResult.NewerVersion else ScanResult.NotBridgey
        }
        val fields = rest.substring(2).split("&")
        if (fields.size != 4) return ScanResult.NotBridgey
        val values = fields.zip(listOf("p" to 16, "s" to 32, "m" to 16, "f" to 32)).map { (field, spec) ->
            if (!field.startsWith("${spec.first}=")) return ScanResult.NotBridgey
            decodeBase64Url(field.substring(2), spec.second) ?: return ScanResult.NotBridgey
        }
        return ScanResult.Code(Payload(values[0], values[1], values[2], values[3]))
    }

    // endregion

    // region explicit point validation and signatures (L4, OQ-6; used by pair-v1)

    private val P = BigInteger("FFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFF", 16)
    private val B = BigInteger("5AC635D8AA3A93E7B3EBBD55769886BC651D06B0CC53B0F63BCE3C3E27D2604B", 16)
    private val TWO = BigInteger.valueOf(2)
    private val THREE = BigInteger.valueOf(3)

    val p256: ECParameterSpec by lazy {
        AlgorithmParameters.getInstance("EC").apply { init(ECGenParameterSpec("secp256r1")) }.getParameterSpec(ECParameterSpec::class.java)
    }

    /**
     * A peer's key point, validated here and not by the JCA provider: 65 bytes, prefix 0x04, 0 <= x, y < p,
     * y^2 = x^3 - 3x + b (mod p). The point at infinity has no such encoding.
     */
    fun validatedPoint(raw: ByteArray): ECPoint? {
        if (raw.size != 65 || raw[0] != 0x04.toByte()) return null
        val x = BigInteger(1, raw.copyOfRange(1, 33))
        val y = BigInteger(1, raw.copyOfRange(33, 65))
        if (x >= P || y >= P) return null
        val left = y.modPow(TWO, P)
        val right = x.modPow(THREE, P).subtract(x.multiply(THREE)).add(B).mod(P)
        return if (left == right) ECPoint(x, y) else null
    }

    fun publicKey(raw: ByteArray): ECPublicKey? =
        validatedPoint(raw)?.let { KeyFactory.getInstance("EC").generatePublic(ECPublicKeySpec(it, p256)) as ECPublicKey }

    fun verifySignature(identityKey: ByteArray, input: ByteArray, der: ByteArray): Boolean {
        val key = publicKey(identityKey) ?: return false
        return runCatching {
            Signature.getInstance("SHA256withECDSA").apply { initVerify(key); update(input) }.verify(der)
        }.getOrDefault(false)
    }

    // endregion

    // region identifiers

    private val UUID_PATTERN = Regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")

    /** A canonical 8-4-4-4-12 UUID string (java.util.UUID.fromString alone accepts shorter forms). */
    fun isUuid(text: String): Boolean = UUID_PATTERN.matches(text)

    fun isLowercaseUuid(text: String): Boolean = isUuid(text) && text == text.lowercase()

    /** The 16 bytes of a UUID string (for comparing ID_M with `mid` by value, L3). */
    fun uuidBytes(text: String): ByteArray? = if (isUuid(text)) hexBytes(text.replace("-", "")) else null

    private fun hexBytes(hex: String) = ByteArray(hex.length / 2) { hex.substring(it * 2, it * 2 + 2).toInt(16).toByte() }

    // endregion

    // region base64 (canonical and exact-size)

    fun base64Url(data: ByteArray): String = Base64.getUrlEncoder().withoutPadding().encodeToString(data)

    fun decodeBase64Url(text: String, size: Int): ByteArray? {
        if (!text.all { it in 'A'..'Z' || it in 'a'..'z' || it in '0'..'9' || it == '-' || it == '_' }) return null
        val data = runCatching { Base64.getUrlDecoder().decode(text) }.getOrNull() ?: return null
        return data.takeIf { it.size == size && base64Url(it) == text }
    }

    /** Standard base64 with padding, canonical (re-encodes to the same text) and of an allowed size. */
    fun decodeBase64(text: String, sizes: IntRange): ByteArray? {
        val data = runCatching { Base64.getDecoder().decode(text) }.getOrNull() ?: return null
        return data.takeIf { it.size in sizes && Base64.getEncoder().encodeToString(it) == text }
    }

    // endregion
}
