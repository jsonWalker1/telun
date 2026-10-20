package dev.bridgey.android

import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.math.BigInteger
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.KeyPair
import java.security.MessageDigest
import java.security.PrivateKey
import java.security.PublicKey
import java.security.SecureRandom
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPublicKeySpec
import java.util.Base64
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

// BLE TRANSPORT POC (experiments/ble-transport-poc, DEBUG builds only) - protocol layer.
//
// Transport-independent: the same framing, handshake and secure channel run over BLE (GATT
// write/notify byte stream) and over the POC's own TCP socket (port 42459, never the production
// 42458). Nothing here touches the production session manager, pairing or trust store - the
// caller passes a signer (this device's existing identity key) and a read-only trusted-key lookup.
//
// Handshake (plaintext JSON, nothing sensitive before authentication):
//   initiator (Mac) -> {t:"hello", v, id, eph, n}
//   responder (phone) -> {t:"hello", v, id, eph, n, sig = identitySign("responder" || T)}
//   initiator -> {t:"auth", sig = identitySign("initiator" || T)}
//   T = "bridgey-poc-v1" \0 transport \0 initiatorId \0 responderId \0 eph_i \0 eph_r \0 n_i \0 n_r
// Each side verifies the other's signature with the identity key it ALREADY trusts for that
// deviceId (unknown device -> rejected). Keys: HKDF-SHA256(ECDH, salt = SHA256(n_i || n_r),
// info = "bridgey-poc-v1|<transport>|i2r" / "|r2i"). Frames after that: [0x01][counter u64][AES-GCM],
// the counter is the nonce suffix and must be exactly the next one (replay / reorder -> rejected).

internal object PocWire {
    const val VERSION = 1
    const val TCP_PORT = 42_459
    const val MAX_FRAME = 64 * 1024
    val SERVICE_UUID: UUID = UUID.fromString("6b2f0001-8f4a-4a6c-9d1e-b1d6e0c0f0a1")
    /** Central (Mac) writes the byte stream here. */
    val RX_UUID: UUID = UUID.fromString("6b2f0002-8f4a-4a6c-9d1e-b1d6e0c0f0a1")
    /** Peripheral (phone) notifies its byte stream here. */
    val TX_UUID: UUID = UUID.fromString("6b2f0003-8f4a-4a6c-9d1e-b1d6e0c0f0a1")
    val CCCD_UUID: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")

    const val TYPE_HANDSHAKE: Byte = 0
    const val TYPE_SEALED: Byte = 1

    /** A frame on the stream: u32 big-endian length, then the payload. */
    fun frame(payload: ByteArray): ByteArray {
        require(payload.size <= MAX_FRAME)
        val n = payload.size
        return byteArrayOf((n ushr 24).toByte(), (n ushr 16).toByte(), (n ushr 8).toByte(), n.toByte()) + payload
    }

    fun handshake(json: JSONObject): ByteArray = frame(byteArrayOf(TYPE_HANDSHAKE) + json.toString().toByteArray(Charsets.UTF_8))
}

/** Reassembles length-prefixed frames from an ordered byte stream delivered in arbitrary chunks. */
internal class PocFrameDecoder(private val maxFrame: Int = PocWire.MAX_FRAME) {
    private val buffer = ByteArrayOutputStream()

    /** Complete frames in order. Throws on an oversized frame (the stream is then unusable). */
    fun push(chunk: ByteArray): List<ByteArray> {
        buffer.write(chunk)
        val frames = mutableListOf<ByteArray>()
        val bytes = buffer.toByteArray()
        var offset = 0
        while (bytes.size - offset >= 4) {
            val length = ((bytes[offset].toInt() and 0xff) shl 24) or ((bytes[offset + 1].toInt() and 0xff) shl 16) or
                ((bytes[offset + 2].toInt() and 0xff) shl 8) or (bytes[offset + 3].toInt() and 0xff)
            check(length in 0..maxFrame) { "frame too large" }
            if (bytes.size - offset - 4 < length) break
            frames += bytes.copyOfRange(offset + 4, offset + 4 + length)
            offset += 4 + length
        }
        buffer.reset()
        if (offset < bytes.size) buffer.write(bytes, offset, bytes.size - offset)
        return frames
    }
}

internal object PocCrypto {
    private val random = SecureRandom()

    fun nonce(): String = Base64.getEncoder().encodeToString(ByteArray(16).also(random::nextBytes))

    fun ephemeral(): KeyPair = Crypto.generateKeyPair()

    fun encode(pair: KeyPair): String = Crypto.encodePublicKey(pair)

    fun sha256(data: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(data)

    /** RFC 5869 HKDF-SHA256 with a single 32-byte block. */
    fun hkdf(ikm: ByteArray, salt: ByteArray, info: String): ByteArray {
        val prk = Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(salt, "HmacSHA256")) }.doFinal(ikm)
        return Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(prk, "HmacSHA256")) }
            .doFinal(info.toByteArray(Charsets.UTF_8) + byteArrayOf(1))
    }

    fun ecdh(private: PrivateKey, remoteBase64: String): ByteArray = KeyAgreement.getInstance("ECDH").apply {
        init(private)
        doPhase(decodePublicKey(Base64.getDecoder().decode(remoteBase64)), true)
    }.generateSecret()

    private fun gcmNonce(counter: Long): ByteArray = ByteArray(4) + ByteArray(8) { i -> (counter ushr (56 - 8 * i)).toByte() }

    fun seal(key: ByteArray, counter: Long, aad: ByteArray, plaintext: ByteArray): ByteArray =
        Cipher.getInstance("AES/GCM/NoPadding").apply {
            init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, gcmNonce(counter)))
            updateAAD(aad)
        }.doFinal(plaintext)

    fun open(key: ByteArray, counter: Long, aad: ByteArray, sealed: ByteArray): ByteArray? = runCatching {
        Cipher.getInstance("AES/GCM/NoPadding").apply {
            init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, gcmNonce(counter)))
            updateAAD(aad)
        }.doFinal(sealed)
    }.getOrNull()

    private fun decodePublicKey(raw: ByteArray): PublicKey {
        require(raw.size == 65 && raw[0] == 4.toByte())
        val parameters = AlgorithmParameters.getInstance("EC").apply { init(ECGenParameterSpec("secp256r1")) }
            .getParameterSpec(ECParameterSpec::class.java)
        val point = ECPoint(BigInteger(1, raw.copyOfRange(1, 33)), BigInteger(1, raw.copyOfRange(33, 65)))
        return KeyFactory.getInstance("EC").generatePublic(ECPublicKeySpec(point, parameters))
    }
}

internal fun pocTranscript(
    transport: String, initiatorId: String, responderId: String,
    initiatorEph: String, responderEph: String, initiatorNonce: String, responderNonce: String,
): ByteArray = listOf("bridgey-poc-v1", transport, initiatorId, responderId, initiatorEph, responderEph, initiatorNonce, responderNonce)
    .joinToString("\u0000").toByteArray(Charsets.UTF_8)

/** The authenticated channel of one transport: per-direction keys, strictly sequential counters. */
internal class PocChannel(private val sendKey: ByteArray, private val receiveKey: ByteArray, val peerId: String, val transport: String) {
    private var sendCounter = 0L
    private var receiveCounter = 0L
    var rejected = 0
        private set

    @Synchronized fun seal(plaintext: ByteArray): ByteArray {
        val counter = sendCounter++
        val header = header(counter)
        return PocWire.frame(header + PocCrypto.seal(sendKey, counter, header, plaintext))
    }

    /** The plaintext, or null for anything not the next authentic frame (tampered, replayed, reordered). */
    @Synchronized fun open(payload: ByteArray): ByteArray? {
        if (payload.size < 9 + 16 || payload[0] != PocWire.TYPE_SEALED) { rejected++; return null }
        var counter = 0L
        for (i in 1..8) counter = (counter shl 8) or (payload[i].toLong() and 0xff)
        if (counter != receiveCounter) { rejected++; return null }
        val plain = PocCrypto.open(receiveKey, counter, payload.copyOfRange(0, 9), payload.copyOfRange(9, payload.size))
            ?: run { rejected++; return null }
        receiveCounter++
        return plain
    }

    private fun header(counter: Long) = byteArrayOf(PocWire.TYPE_SEALED) + ByteArray(8) { i -> (counter ushr (56 - 8 * i)).toByte() }
}

internal class PocHandshakeException(val reason: String) : Exception(reason)

/** Responder side (the phone). One instance per incoming transport connection. */
internal class PocResponder(
    private val localId: String,
    private val sign: (ByteArray) -> String?,
    private val trustedKey: (String) -> String?,
    private val transport: String,
) {
    private var transcript: ByteArray? = null
    private var peerId: String? = null
    private var peerKey: String? = null
    private var shared: ByteArray? = null
    private var salt: ByteArray? = null

    /** The reply to the initiator's hello. Throws PocHandshakeException (untrusted peer, bad message, no identity). */
    fun onHello(hello: JSONObject): JSONObject {
        if (hello.optString("t") != "hello" || hello.optInt("v") != PocWire.VERSION) throw PocHandshakeException("bad_hello")
        val id = hello.optString("id").takeIf { it.isNotEmpty() } ?: throw PocHandshakeException("bad_hello")
        val key = trustedKey(id) ?: throw PocHandshakeException("untrusted_peer")
        val remoteEph = hello.optString("eph")
        val remoteNonce = hello.optString("n")
        val pair = PocCrypto.ephemeral()
        val eph = PocCrypto.encode(pair)
        val nonce = PocCrypto.nonce()
        val t = pocTranscript(transport, id, localId, remoteEph, eph, remoteNonce, nonce)
        val signature = sign("responder".toByteArray() + t) ?: throw PocHandshakeException("identity_unavailable")
        shared = runCatching { PocCrypto.ecdh(pair.private, remoteEph) }.getOrNull() ?: throw PocHandshakeException("bad_hello")
        salt = PocCrypto.sha256(Base64.getDecoder().decode(remoteNonce) + Base64.getDecoder().decode(nonce))
        transcript = t
        peerId = id
        peerKey = key
        return JSONObject().put("t", "hello").put("v", PocWire.VERSION).put("id", localId).put("eph", eph).put("n", nonce).put("sig", signature)
    }

    /** The channel once the initiator proved its identity. */
    fun onAuth(auth: JSONObject): PocChannel {
        val t = transcript ?: throw PocHandshakeException("unexpected_auth")
        if (auth.optString("t") != "auth") throw PocHandshakeException("bad_auth")
        if (!Crypto.verifySignature(peerKey!!, "initiator".toByteArray() + t, auth.optString("sig"))) throw PocHandshakeException("bad_signature")
        return PocChannel(
            sendKey = PocCrypto.hkdf(shared!!, salt!!, "bridgey-poc-v1|$transport|r2i"),
            receiveKey = PocCrypto.hkdf(shared!!, salt!!, "bridgey-poc-v1|$transport|i2r"),
            peerId = peerId!!, transport = transport,
        )
    }
}

/** Initiator side (the Mac in hardware tests; also used by JVM tests). */
internal class PocInitiator(
    private val localId: String,
    private val expectedPeerId: String,
    private val sign: (ByteArray) -> String?,
    private val trustedKey: (String) -> String?,
    private val transport: String,
) {
    private val pair = PocCrypto.ephemeral()
    private val eph = PocCrypto.encode(pair)
    private val nonce = PocCrypto.nonce()

    fun hello(): JSONObject = JSONObject().put("t", "hello").put("v", PocWire.VERSION).put("id", localId).put("eph", eph).put("n", nonce)

    /** The auth message and the channel. Throws when the responder is not the expected trusted peer. */
    fun onHello(reply: JSONObject): Pair<JSONObject, PocChannel> {
        val id = reply.optString("id")
        if (id != expectedPeerId) throw PocHandshakeException("unexpected_peer")
        val key = trustedKey(id) ?: throw PocHandshakeException("untrusted_peer")
        val t = pocTranscript(transport, localId, id, eph, reply.optString("eph"), nonce, reply.optString("n"))
        if (!Crypto.verifySignature(key, "responder".toByteArray() + t, reply.optString("sig"))) throw PocHandshakeException("bad_signature")
        val signature = sign("initiator".toByteArray() + t) ?: throw PocHandshakeException("identity_unavailable")
        val shared = PocCrypto.ecdh(pair.private, reply.optString("eph"))
        val salt = PocCrypto.sha256(Base64.getDecoder().decode(nonce) + Base64.getDecoder().decode(reply.optString("n")))
        return JSONObject().put("t", "auth").put("sig", signature) to PocChannel(
            sendKey = PocCrypto.hkdf(shared, salt, "bridgey-poc-v1|$transport|i2r"),
            receiveKey = PocCrypto.hkdf(shared, salt, "bridgey-poc-v1|$transport|r2i"),
            peerId = id, transport = transport,
        )
    }
}

/**
 * Logical-operation state of one logical peer, shared by all its transports: an operation id is
 * applied at most once whichever transport delivers it, and keyed state only moves forward.
 */
internal class PocPeerState(private val limit: Int = 4_096) {
    private val seen = LinkedHashSet<String>()
    private val versions = mutableMapOf<String, Long>()
    var duplicates = 0
        private set
    var stale = 0
        private set

    /** "applied", "duplicate" (same operation again) or "stale" (an older version of keyed state). */
    @Synchronized fun apply(op: String, key: String? = null, version: Long? = null): String {
        if (!seen.add(op)) { duplicates++; return "duplicate" }
        while (seen.size > limit) seen.remove(seen.first())
        if (key != null && version != null) {
            val current = versions[key]
            if (current != null && version <= current) { stale++; return "stale" }
            versions[key] = version
        }
        return "applied"
    }

    @Synchronized fun version(key: String): Long? = versions[key]
}
