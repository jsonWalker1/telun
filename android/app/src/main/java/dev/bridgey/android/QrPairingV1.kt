package dev.bridgey.android

import java.math.BigInteger
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.MessageDigest
import java.security.PrivateKey
import java.security.Signature
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPrivateKeySpec
import java.security.spec.ECPublicKeySpec
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

// QR PAIRING V1 - the pure protocol core of docs/QR_PAIRING_V1.md §3-§5: the QR payload, the canonical
// transcript (TLV), the TLS 1.3-style key schedule keyed by the QR secret, the binder, Finished and Done
// MACs, the check code, the hand-over to the v1 session, the one-record AEAD per direction, explicit point
// validation and the strict decoders for the qrpair.* messages and the encrypted auth records.
//
// Nothing here touches the network, a session, the trust store or the UI (phase 1). Every byte is pinned
// by protocol/test-vectors/qr-pairing-v1.json, which an independent stdlib-only Python reference produces
// (protocol/tools/qr_pairing_v1_reference.py). The Mac mirror is QrPairingV1.swift.

internal object QrPairingV1 {
    const val LABEL = "bridgey-qr1"
    const val VERSION: Byte = 1
    const val MAX_RECORD_BYTES = 512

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

    // region §4.2 transcript

    fun item(tag: Int, value: ByteArray): ByteArray {
        require(value.size <= 0xFFFF)
        return byteArrayOf(tag.toByte(), (value.size shr 8).toByte(), value.size.toByte()) + value
    }

    /** CTX: label, version, pid, mid, mfp and the handshake id, in this order. */
    fun context(pid: ByteArray, macId: ByteArray, macFingerprint: ByteArray, handshakeId: String): ByteArray =
        item(0x01, LABEL.toByteArray()) + item(0x02, byteArrayOf(VERSION)) + item(0x03, pid) + item(0x04, macId) +
            item(0x05, macFingerprint) + item(0x06, handshakeId.toByteArray(Charsets.US_ASCII))

    /** TH(...) = SHA-256 of the concatenation. */
    fun transcriptHash(vararg parts: ByteArray): ByteArray =
        MessageDigest.getInstance("SHA-256").apply { parts.forEach(::update) }.digest()

    // endregion

    // region §5.1 functions

    val EMPTY: ByteArray = transcriptHash()

    fun mac(key: ByteArray, data: ByteArray): ByteArray =
        Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(key, "HmacSHA256")) }.doFinal(data)

    fun extract(salt: ByteArray, ikm: ByteArray): ByteArray = mac(salt, ikm)

    private fun expand(prk: ByteArray, info: ByteArray, length: Int): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        var block = ByteArray(0)
        var counter = 1
        while (out.size() < length) {
            block = mac(prk, block + info + byteArrayOf(counter.toByte()))
            out.write(block)
            counter++
        }
        return out.toByteArray().copyOf(length)
    }

    fun expandLabel(secret: ByteArray, label: String, context: ByteArray, length: Int): ByteArray {
        val full = "$LABEL $label".toByteArray()
        val info = byteArrayOf((length shr 8).toByte(), length.toByte(), full.size.toByte()) + full +
            byteArrayOf(context.size.toByte()) + context
        return expand(secret, info, length)
    }

    fun deriveSecret(secret: ByteArray, label: String, transcript: ByteArray): ByteArray = expandLabel(secret, label, transcript, 32)

    /** Constant-time comparison for every MAC (§5.4). */
    fun macEquals(a: ByteArray, b: ByteArray): Boolean = MessageDigest.isEqual(a, b)

    // endregion

    // region §5.2-§5.5 key schedule

    class DirectionKeys(val secret: ByteArray) {
        val key: ByteArray = expandLabel(secret, "key", ByteArray(0), 32)
        val iv: ByteArray = expandLabel(secret, "iv", ByteArray(0), 12)
        val finishedKey: ByteArray = expandLabel(secret, "finished", ByteArray(0), 32)
    }

    /**
     * From the QR secret alone: ES and the binder (§5.3). [binderFinishedKey] can be computed when the
     * offer is created, so a wrong binder costs one HMAC.
     */
    class EarlySecret(pairingSecret: ByteArray) {
        val es: ByteArray = extract(ByteArray(32), pairingSecret)
        val binderKey: ByteArray = deriveSecret(es, "init binder", EMPTY)
        val binderFinishedKey: ByteArray = expandLabel(binderKey, "finished", ByteArray(0), 32)

        /** binder = HMAC(binder_finished, SHA-256(CTX || T_1')). */
        fun binder(context: ByteArray, phoneEphemeralKey: ByteArray, phoneNonce: ByteArray): ByteArray =
            mac(binderFinishedKey, transcriptHash(context, item(0x10, phoneEphemeralKey) + item(0x11, phoneNonce)))

        /** HS, both directions and MS once the ECDH secret Z and TH2 exist. */
        fun handshake(sharedSecret: ByteArray, th2: ByteArray): Handshake {
            val hs = extract(deriveSecret(es, "derived", EMPTY), sharedSecret)
            return Handshake(
                hs = hs,
                macToPhone = DirectionKeys(deriveSecret(hs, "m2p hs", th2)),
                phoneToMac = DirectionKeys(deriveSecret(hs, "p2m hs", th2)),
                master = extract(deriveSecret(hs, "derived", EMPTY), ByteArray(32)),
            )
        }
    }

    class Handshake(val hs: ByteArray, val macToPhone: DirectionKeys, val phoneToMac: DirectionKeys, val master: ByteArray) {
        fun doneMac(th4: ByteArray): ByteArray = mac(deriveSecret(master, "m2p done", th4), th4)

        /** DONE_P is over TH(T_1..T_5) but keyed from TH4 (§5.2, §5.4). */
        fun donePhone(th4: ByteArray, th5: ByteArray): ByteArray = mac(deriveSecret(master, "p2m done", th4), th5)

        /** The check code shown on both screens: 6 digits (§5.5). Not a secret, never logged. */
        fun checkCode(th4: ByteArray): Int =
            (expandLabel(master, "display check", th4, 4).fold(0L) { acc, b -> (acc shl 8) or (b.toLong() and 0xFF) } % 1_000_000).toInt()

        /** The v1 session key (Session.pairingKey) of the session that follows (decision B). */
        fun sessionKey(th4: ByteArray): ByteArray = deriveSecret(master, "v1 session key", th4)

        /** The v1 session id: a lowercase version-4-shaped UUID (the channels convert it to 16 bytes). */
        fun sessionId(th4: ByteArray): String {
            val bytes = expandLabel(master, "v1 session id", th4, 16)
            bytes[6] = ((bytes[6].toInt() and 0x0F) or 0x40).toByte()
            bytes[8] = ((bytes[8].toInt() and 0x3F) or 0x80).toByte()
            val hex = bytes.joinToString("") { "%02x".format(it) }
            return "${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}"
        }
    }

    /**
     * The signed bytes: a role-specific context string, a zero byte and the transcript hash, in the shape
     * of TLS CertificateVerify (§5.4). The two contexts never cross with each other or bridgey-auth-v1.
     */
    fun signatureInput(mac: Boolean, transcriptHash: ByteArray): ByteArray =
        (if (mac) "bridgey-qr1 mac signature" else "bridgey-qr1 phone signature").toByteArray() + byteArrayOf(0) + transcriptHash

    // endregion

    // region D2: one AES-256-GCM record per direction, nonce = IV

    fun macAuthAad(pid: ByteArray): ByteArray = "bridgey-qr1 mac_auth".toByteArray() + pid
    fun phoneAuthAad(pid: ByteArray): ByteArray = "bridgey-qr1 phone_auth".toByteArray() + pid

    /**
     * B-4: each direction key seals exactly one record (nonce = IV). The first call consumes the sealer,
     * whether or not sealing succeeds; every later call throws [IllegalStateException].
     */
    class OneShotSealer(private val keys: DirectionKeys) {
        private var used = false

        @Synchronized
        fun seal(plaintext: ByteArray, aad: ByteArray): ByteArray {
            check(!used) { "sealer already used" }
            used = true
            return seal(plaintext, keys, aad)
        }
    }

    /** Only through [OneShotSealer], so no key seals twice. */
    private fun seal(plaintext: ByteArray, keys: DirectionKeys, aad: ByteArray): ByteArray =
        Cipher.getInstance("AES/GCM/NoPadding").apply {
            init(Cipher.ENCRYPT_MODE, SecretKeySpec(keys.key, "AES"), GCMParameterSpec(128, keys.iv))
            updateAAD(aad)
        }.doFinal(plaintext)

    fun open(record: ByteArray, keys: DirectionKeys, aad: ByteArray): ByteArray? {
        if (record.size <= 16 || record.size > MAX_RECORD_BYTES) return null
        return runCatching {
            Cipher.getInstance("AES/GCM/NoPadding").apply {
                init(Cipher.DECRYPT_MODE, SecretKeySpec(keys.key, "AES"), GCMParameterSpec(128, keys.iv))
                updateAAD(aad)
            }.doFinal(record)
        }.getOrNull()
    }

    // endregion

    // region §5.2 explicit point validation and ECDH (L4, OQ-6)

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

    fun privateKey(scalar: ByteArray): PrivateKey = KeyFactory.getInstance("EC").generatePrivate(ECPrivateKeySpec(BigInteger(1, scalar), p256))

    /** Z = x-coordinate of ECDH, 32 bytes; an invalid point or an all-zero Z aborts (null). */
    fun sharedSecret(privateKey: PrivateKey, peer: ByteArray): ByteArray? {
        val key = publicKey(peer) ?: return null
        val z = runCatching {
            KeyAgreement.getInstance("ECDH").apply { init(privateKey); doPhase(key, true) }.generateSecret()
        }.getOrNull() ?: return null
        return z.takeIf { it.size == 32 && it.any { b -> b != 0.toByte() } }
    }

    fun verifySignature(identityKey: ByteArray, input: ByteArray, der: ByteArray): Boolean {
        val key = publicKey(identityKey) ?: return false
        return runCatching {
            Signature.getInstance("SHA256withECDSA").apply { initVerify(key); update(input) }.verify(der)
        }.getOrDefault(false)
    }

    // endregion

    // region §4.3 encrypted auth payloads (T_3, T_4)

    class Authentication(
        /** The exact deviceId string carried in ID_M / ID_P (36 characters). */
        val deviceId: String,
        val name: String,
        /** X9.63 identity key, 65 bytes. */
        val identityKey: ByteArray,
        /** DER ECDSA signature (SIG_M / SIG_P value). */
        val signature: ByteArray,
        /** FIN_M / FIN_P value (32 bytes). */
        val finished: ByteArray,
        /** The ID_* items exactly as received, for the transcript. */
        val identityItems: ByteArray,
        /** The signature item exactly as received, for the transcript. */
        val signatureItem: ByteArray,
    )

    /**
     * T_3 = ID_M || SIG_M || FIN_M; T_4 adds the platform item (0x45 = "android"). Exact items, order and
     * sizes; anything else is rejected (null).
     */
    fun parseAuthentication(plaintext: ByteArray, mac: Boolean): Authentication? {
        val items = mutableListOf<Triple<Int, ByteArray, ByteArray>>()
        var index = 0
        while (index < plaintext.size) {
            if (plaintext.size - index < 3) return null
            val tag = plaintext[index].toInt() and 0xFF
            val length = ((plaintext[index + 1].toInt() and 0xFF) shl 8) or (plaintext[index + 2].toInt() and 0xFF)
            val start = index + 3
            if (plaintext.size - start < length) return null
            items += Triple(tag, plaintext.copyOfRange(start, start + length), plaintext.copyOfRange(index, start + length))
            index = start + length
        }
        val tags = if (mac) listOf(0x30, 0x31, 0x32, 0x33, 0x34) else listOf(0x40, 0x41, 0x42, 0x45, 0x43, 0x44)
        if (items.map { it.first } != tags) return null
        val value = items.associate { it.first to it.second }
        val base = if (mac) 0x30 else 0x40
        val idBytes = value.getValue(base)
        if (idBytes.size != 36 || idBytes.any { it < 0 }) return null
        val id = String(idBytes, Charsets.US_ASCII)
        if (!isUuid(id)) return null
        val nameBytes = value.getValue(base + 1)
        if (nameBytes.size !in 1..64) return null
        val name = strictUtf8(nameBytes) ?: return null
        val key = value.getValue(base + 2)
        if (key.size != 65 || validatedPoint(key) == null) return null
        val signature = value.getValue(base + 3)
        val finished = value.getValue(base + 4)
        if (signature.size !in 8..72 || finished.size != 32) return null
        // N6: the phone's deviceId travels in lowercase; the platform item says "android" (decision A).
        if (!mac && (id != id.lowercase() || !value.getValue(0x45).contentEquals("android".toByteArray()))) return null
        val identityCount = if (mac) 3 else 4
        val identityItems = items.take(identityCount).fold(ByteArray(0)) { acc, it -> acc + it.third }
        return Authentication(id, name, key, signature, finished, identityItems, items[identityCount].third)
    }

    private fun strictUtf8(bytes: ByteArray): String? = runCatching {
        Charsets.UTF_8.newDecoder()
            .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
            .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT)
            .decode(java.nio.ByteBuffer.wrap(bytes)).toString()
    }.getOrNull()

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

/**
 * One qrpair.* line, decoded strictly from the raw text: exact keys for its kind (unknown or duplicate keys
 * rejected), `v` only as the JSON number 1, canonical base64 of exact sizes, a lowercase UUID as the
 * handshake id. Not the app's lenient Message decoder (N5).
 */
internal sealed class QrPairingMessage(val handshakeId: String) {
    class Initiate(handshakeId: String, val pid: ByteArray, val ephemeralKey: ByteArray, val nonce: ByteArray, val binder: ByteArray) :
        QrPairingMessage(handshakeId)
    class Response(handshakeId: String, val ephemeralKey: ByteArray, val nonce: ByteArray) : QrPairingMessage(handshakeId)
    class MacAuth(handshakeId: String, val record: ByteArray) : QrPairingMessage(handshakeId)
    class PhoneAuth(handshakeId: String, val record: ByteArray) : QrPairingMessage(handshakeId)
    class Done(handshakeId: String, val mac: ByteArray) : QrPairingMessage(handshakeId)
    class Reject(handshakeId: String, val reason: RejectReason) : QrPairingMessage(handshakeId)

    enum class RejectReason(val wire: String) { EXPIRED_OR_UNKNOWN("expired_or_unknown"), BUSY("busy"), DECLINED("declined"), FAILED("failed"), UNSUPPORTED("unsupported") }

    /** The line to send: fixed key order, standard base64 with padding. */
    fun encoded(): String {
        fun b64(d: ByteArray) = Base64.getEncoder().encodeToString(d)
        fun field(key: String, value: String) = "\"$key\":\"$value\""
        val parts = when (this) {
            is Initiate -> listOf(field("kind", "qrpair.init"), field("sessionId", handshakeId), "\"v\":1", field("pid", b64(pid)),
                field("ephemeralKey", b64(ephemeralKey)), field("nonce", b64(nonce)), field("binder", b64(binder)))
            is Response -> listOf(field("kind", "qrpair.resp"), field("sessionId", handshakeId), field("ephemeralKey", b64(ephemeralKey)),
                field("nonce", b64(nonce)))
            is MacAuth -> listOf(field("kind", "qrpair.mac_auth"), field("sessionId", handshakeId), field("record", b64(record)))
            is PhoneAuth -> listOf(field("kind", "qrpair.phone_auth"), field("sessionId", handshakeId), field("record", b64(record)))
            is Done -> listOf(field("kind", "qrpair.done"), field("sessionId", handshakeId), field("mac", b64(mac)))
            is Reject -> listOf(field("kind", "qrpair.reject"), field("sessionId", handshakeId), field("reason", reason.wire))
        }
        return parts.joinToString(",", "{", "}")
    }

    companion object {
        val KINDS = setOf("qrpair.init", "qrpair.resp", "qrpair.mac_auth", "qrpair.phone_auth", "qrpair.done", "qrpair.reject")

        fun decode(line: String): QrPairingMessage? {
            if (line.toByteArray().size > 65_536) return null
            val obj = StrictJson.parse(line) ?: return null
            val kind = obj["kind"] as? StrictJson.Value.Text ?: return null
            val id = (obj["sessionId"] as? StrictJson.Value.Text)?.text ?: return null
            if (!QrPairingV1.isLowercaseUuid(id)) return null
            fun keys(vararg expected: String) = obj.keys == setOf("kind", "sessionId", *expected)
            fun bytes(key: String, sizes: IntRange) = (obj[key] as? StrictJson.Value.Text)?.let { QrPairingV1.decodeBase64(it.text, sizes) }
            return when (kind.text) {
                "qrpair.init" -> {
                    if (!keys("v", "pid", "ephemeralKey", "nonce", "binder") || obj["v"] != StrictJson.Value.Integer(1)) return null
                    Initiate(id, bytes("pid", 16..16) ?: return null, bytes("ephemeralKey", 65..65) ?: return null,
                        bytes("nonce", 32..32) ?: return null, bytes("binder", 32..32) ?: return null)
                }
                "qrpair.resp" -> {
                    if (!keys("ephemeralKey", "nonce")) return null
                    Response(id, bytes("ephemeralKey", 65..65) ?: return null, bytes("nonce", 32..32) ?: return null)
                }
                "qrpair.mac_auth", "qrpair.phone_auth" -> {
                    if (!keys("record")) return null
                    val record = bytes("record", 17..QrPairingV1.MAX_RECORD_BYTES) ?: return null
                    if (kind.text == "qrpair.mac_auth") MacAuth(id, record) else PhoneAuth(id, record)
                }
                "qrpair.done" -> if (keys("mac")) Done(id, bytes("mac", 32..32) ?: return null) else null
                "qrpair.reject" -> {
                    if (!keys("reason")) return null
                    val wire = (obj["reason"] as? StrictJson.Value.Text)?.text ?: return null
                    Reject(id, RejectReason.entries.firstOrNull { it.wire == wire } ?: return null)
                }
                else -> null
            }
        }
    }
}

/**
 * A minimal strict JSON reader for the flat qrpair.* objects: string keys, values that are strings without
 * escapes or non-negative integers; no nesting, no true/false/null, no fractions or exponents, no duplicate
 * keys, nothing after the object.
 */
internal object StrictJson {
    sealed interface Value {
        data class Text(val text: String) : Value
        data class Integer(val value: Int) : Value
    }

    fun parse(text: String): Map<String, Value>? {
        // B-2: printable ASCII only (§4.1), the same rule as the Mac's decoder.
        if (text.any { it < ' ' || it > '~' }) return null
        var i = 0
        fun skip() { while (i < text.length && text[i] == ' ') i++ }
        fun take(c: Char): Boolean { skip(); return if (i < text.length && text[i] == c) { i++; true } else false }
        fun string(): String? {
            if (!take('"')) return null
            val start = i
            while (i < text.length) {
                val c = text[i]
                if (c == '"') return text.substring(start, i).also { i++ }
                if (c == '\\' || c < ' ') return null
                i++
            }
            return null
        }
        val result = LinkedHashMap<String, Value>()
        if (!take('{')) return null
        if (!take('}')) {
            do {
                val key = string() ?: return null
                if (!take(':') || key in result) return null
                skip()
                if (i < text.length && text[i] == '"') {
                    result[key] = Value.Text(string() ?: return null)
                } else {
                    val start = i
                    while (i < text.length && text[i] in '0'..'9') i++
                    val digits = text.substring(start, i)
                    if (digits.isEmpty() || (digits.length > 1 && digits.startsWith("0")) || digits.length > 9) return null
                    result[key] = Value.Integer(digits.toInt())
                }
            } while (take(','))
            if (!take('}')) return null
        }
        skip()
        return if (i == text.length) result else null
    }
}
