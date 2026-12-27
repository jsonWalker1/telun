package dev.telun.android

import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.security.KeyPair
import java.util.UUID

// BLE TRANSPORT (Phase B1, off by default) - pure protocol layer: GATT byte-stream framing, the link
// handshake and the sealed link channel. No Android Bluetooth API here (JVM unit tests).
//
// A BLE link is an extra authenticated transport channel to an ALREADY TRUSTED device. It is not a
// session: PeerSessionManager, pairing, features and routing never see it. Trust comes only from the
// existing trust registry and identity keys, and the handshake reuses the production primitives of a
// trusted reconnect (docs/protocol.md "BLE link (ble.link.v1)"):
//   Mac (initiator)  -> ble.offer   {linkId, deviceId, publicKey}                     (ephemeral P-256)
//   phone (responder)-> ble.answer  {linkId, deviceId, publicKey, identityKey, proof, signature}
//   Mac              -> ble.confirm {linkId, deviceId, identityKey, proof, signature}
//   phone            -> sealed {"t":"ready"}  (key confirmation; the Mac uses the link only after it)
// key       = Crypto.pairingMaterial(ephemeral ECDH, sessionId = linkId)  ("bridgey-pairing-v1")
// proof     = Crypto.confirmationProof(key, linkId, ownDeviceId, ownIdentityKey)
// signature = identity signature over "bridgey-ble-auth-v1" \0 linkId \0 macId \0 phoneId \0 macEph \0 phoneEph
//             (production "bridgey-auth-v1" transcript shape, own label: never valid for a TCP session)
// keys      = ChannelSecurity.deriveChannelKey(key, linkId, "ble", "i2r" | "r2i")
// frames    = [0x01][12-byte nonce][AES-GCM(u64 sequence || JSON)] - ChannelSecurity.seal/open; the
//             sequence must be exactly the next one (replay / reorder / drop -> the link is closed).
// An identity key must EQUAL the pinned one: a device that is not trusted never gets past the offer.

internal object BleWire {
    const val VERSION = 1
    /** Distinct from the debug-only POC service: both can never answer for each other. */
    val SERVICE_UUID: UUID = UUID.fromString("8f700001-bbf7-48b7-b961-96ea99d3934c")
    /** Central (Mac) writes its byte stream here (write without response). */
    val RX_UUID: UUID = UUID.fromString("8f700002-bbf7-48b7-b961-96ea99d3934c")
    /** Peripheral (phone) notifies its byte stream here. */
    val TX_UUID: UUID = UUID.fromString("8f700003-bbf7-48b7-b961-96ea99d3934c")
    val CCCD_UUID: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")

    /**
     * P5: the only application kinds the phone accepts over a link (the Mac-to-phone BLE table of
     * PeerDelivery). Security work must not widen this; KVM, files and video never travel over BLE (BleTransportTest pins the set).
     */
    val PHONE_ACCEPTED_MESSAGE_KINDS: Set<String> = PeerDelivery.BLE_KINDS_MAC_TO_PHONE

    const val TYPE_HANDSHAKE: Byte = 0
    const val TYPE_SEALED: Byte = 1
    /** Small messages only (BLE carries ~14 KB/s, measured). */
    const val MAX_FRAME = 16 * 1024
    /** Before authentication nothing larger than a handshake message is accepted. */
    const val MAX_HANDSHAKE_FRAME = 2 * 1024
    const val TRANSCRIPT_LABEL = "bridgey-ble-auth-v1"
    const val KEY_PURPOSE = "ble"

    /** An attribute value is at most 512 bytes even when the MTU allows more (514 corrupted the stream - measured). */
    fun chunkSize(mtu: Int): Int = (mtu - 3).coerceIn(20, 512)

    /** u32 big-endian length, then the payload. */
    fun frame(payload: ByteArray): ByteArray {
        require(payload.size <= MAX_FRAME) { "frame too large" }
        val n = payload.size
        return byteArrayOf((n ushr 24).toByte(), (n ushr 16).toByte(), (n ushr 8).toByte(), n.toByte()) + payload
    }

    fun handshake(json: JSONObject): ByteArray = frame(byteArrayOf(TYPE_HANDSHAKE) + json.toString().toByteArray(Charsets.UTF_8))

    /** P5: an application message over a link - the same plaintext payload the TCP session would encrypt. */
    const val MAX_MESSAGE_PLAINTEXT = 8 * 1024

    fun appMessage(kind: String, plaintext: ByteArray): JSONObject? =
        if (plaintext.size > MAX_MESSAGE_PLAINTEXT) null
        else JSONObject().put("t", "msg").put("kind", kind).put("p", String(plaintext, Charsets.UTF_8))

    /** The (kind, plaintext) of a received application message; null for a kind not accepted here or an oversized one. */
    fun parseAppMessage(message: JSONObject, accepted: Set<String>): Pair<String, ByteArray>? {
        if (message.optString("t") != "msg") return null
        val kind = message.optString("kind").takeIf { it in accepted } ?: return null
        val text = message.opt("p") as? String ?: return null
        val plaintext = text.toByteArray(Charsets.UTF_8)
        return if (plaintext.size > MAX_MESSAGE_PLAINTEXT) null else kind to plaintext
    }

    fun transcript(linkId: String, initiatorId: String, responderId: String, initiatorEph: String, responderEph: String): ByteArray =
        listOf(TRANSCRIPT_LABEL, linkId, initiatorId, responderId, initiatorEph, responderEph)
            .joinToString("\u0000").toByteArray(Charsets.UTF_8)
}

/** Thrown by the decoder for a stream that can no longer be trusted (the link is then closed). */
internal class BleFrameException(val reason: String) : Exception(reason)

/** Reassembles length-prefixed frames from an ordered byte stream delivered in arbitrary chunks. */
internal class BleFrameDecoder {
    private val buffer = ByteArrayOutputStream()
    /** Raised to MAX_FRAME once the link is authenticated. */
    var maxFrame = BleWire.MAX_HANDSHAKE_FRAME

    fun push(chunk: ByteArray): List<ByteArray> {
        buffer.write(chunk)
        val bytes = buffer.toByteArray()
        val frames = mutableListOf<ByteArray>()
        var offset = 0
        while (bytes.size - offset >= 4) {
            val length = ((bytes[offset].toInt() and 0xff) shl 24) or ((bytes[offset + 1].toInt() and 0xff) shl 16) or
                ((bytes[offset + 2].toInt() and 0xff) shl 8) or (bytes[offset + 3].toInt() and 0xff)
            if (length !in 1..maxFrame) throw BleFrameException("bad_frame_length")
            if (bytes.size - offset - 4 < length) break
            frames += bytes.copyOfRange(offset + 4, offset + 4 + length)
            offset += 4 + length
        }
        buffer.reset()
        if (offset < bytes.size) buffer.write(bytes, offset, bytes.size - offset)
        if (buffer.size() > maxFrame + 4) throw BleFrameException("bad_frame_length")
        return frames
    }
}

/** One direction pair of an authenticated link: per-direction keys, strictly sequential frames. */
internal class BleLinkCipher(private val sendKey: ByteArray, private val receiveKey: ByteArray) {
    private var sendSequence = 0L
    private var receiveSequence = 0L

    @Synchronized fun seal(message: JSONObject): ByteArray {
        val plaintext = longBytes(sendSequence) + message.toString().toByteArray(Charsets.UTF_8)
        val (nonce, ciphertext) = ChannelSecurity.seal(sendKey, plaintext)
        val frame = BleWire.frame(byteArrayOf(BleWire.TYPE_SEALED) + nonce + ciphertext) // throws when too large
        sendSequence++ // only a frame that exists uses up a sequence number
        return frame
    }

    /** The message, or null for anything that is not the next authentic frame (the caller closes the link). */
    @Synchronized fun open(payload: ByteArray): JSONObject? {
        if (payload.size < 1 + FRAME_NONCE_BYTES + 8 + 16 || payload[0] != BleWire.TYPE_SEALED) return null
        val nonce = payload.copyOfRange(1, 1 + FRAME_NONCE_BYTES)
        val plaintext = ChannelSecurity.open(receiveKey, nonce, payload.copyOfRange(1 + FRAME_NONCE_BYTES, payload.size)) ?: return null
        var sequence = 0L
        for (i in 0 until 8) sequence = (sequence shl 8) or (plaintext[i].toLong() and 0xff)
        if (sequence != receiveSequence) return null
        val message = runCatching { JSONObject(String(plaintext, 8, plaintext.size - 8, Charsets.UTF_8)) }.getOrNull() ?: return null
        receiveSequence++
        return message
    }

    private fun longBytes(value: Long) = ByteArray(8) { i -> (value ushr (56 - 8 * i)).toByte() }

    companion object {
        fun forResponder(key: ByteArray, linkId: String) = BleLinkCipher(
            sendKey = ChannelSecurity.deriveChannelKey(key, linkId, BleWire.KEY_PURPOSE, "r2i"),
            receiveKey = ChannelSecurity.deriveChannelKey(key, linkId, BleWire.KEY_PURPOSE, "i2r"),
        )

        fun forInitiator(key: ByteArray, linkId: String) = BleLinkCipher(
            sendKey = ChannelSecurity.deriveChannelKey(key, linkId, BleWire.KEY_PURPOSE, "i2r"),
            receiveKey = ChannelSecurity.deriveChannelKey(key, linkId, BleWire.KEY_PURPOSE, "r2i"),
        )
    }
}

/** A handshake that cannot complete. [reason] is a fixed diagnostic token, never peer-supplied text. */
internal class BleHandshakeException(val reason: String) : Exception(reason)

/** This device's identity, read-only: the production identity key and its signer. */
internal class BleIdentity(val deviceId: String, val identityKey: () -> String?, val sign: (ByteArray) -> String?)

/** Responder side (the phone): one instance per BLE connection. */
internal class BleResponderHandshake(
    private val local: BleIdentity,
    /** The pinned identity key of a trusted device, null when it is not trusted. */
    private val trustedKey: (String) -> String?,
) {
    private var linkId: String? = null
    private var peerId: String? = null
    private var key: ByteArray? = null
    private var transcript: ByteArray? = null

    /** The reply to ble.offer. Throws [BleHandshakeException] - "not_trusted" before any key work. */
    fun onOffer(offer: JSONObject): JSONObject {
        if (linkId != null) throw BleHandshakeException("unexpected_offer")
        if (offer.optString("k") != "ble.offer" || offer.optInt("v") != BleWire.VERSION) throw BleHandshakeException("bad_offer")
        val id = offer.optString("linkId").takeIf(::isUuid) ?: throw BleHandshakeException("bad_offer")
        val remoteId = offer.optString("deviceId").takeIf(::isUuid) ?: throw BleHandshakeException("bad_offer")
        trustedKey(remoteId) ?: throw BleHandshakeException("not_trusted")
        val remoteEph = offer.optString("publicKey").takeIf(String::isNotEmpty) ?: throw BleHandshakeException("bad_offer")
        val pair: KeyPair = Crypto.generateKeyPair()
        val eph = Crypto.encodePublicKey(pair)
        val material = runCatching { Crypto.pairingMaterial(pair, remoteEph, id) }.getOrNull() ?: throw BleHandshakeException("bad_offer")
        val t = BleWire.transcript(id, remoteId, local.deviceId, remoteEph, eph)
        val identityKey = local.identityKey() ?: throw BleHandshakeException("identity_unavailable")
        val signature = local.sign(t) ?: throw BleHandshakeException("identity_unavailable")
        linkId = id
        peerId = remoteId
        key = material.key
        transcript = t
        return JSONObject()
            .put("k", "ble.answer").put("v", BleWire.VERSION).put("linkId", id).put("deviceId", local.deviceId)
            .put("publicKey", eph).put("identityKey", identityKey)
            .put("proof", Crypto.confirmationProof(material.key, id, local.deviceId, identityKey))
            .put("signature", signature)
    }

    /** The authenticated peer and its channel once ble.confirm verifies. */
    fun onConfirm(confirm: JSONObject): Pair<String, BleLinkCipher> {
        val id = linkId ?: throw BleHandshakeException("unexpected_confirm")
        val remoteId = peerId!!
        if (confirm.optString("k") != "ble.confirm" || confirm.optString("linkId") != id || confirm.optString("deviceId") != remoteId) {
            throw BleHandshakeException("bad_confirm")
        }
        // Trust is re-read: a device forgotten during the handshake is refused.
        val pinned = trustedKey(remoteId) ?: throw BleHandshakeException("not_trusted")
        val identityKey = confirm.optString("identityKey")
        if (identityKey != pinned) throw BleHandshakeException("identity_mismatch")
        if (!Crypto.verifyConfirmationProof(key!!, id, remoteId, identityKey, confirm.optString("proof"))) throw BleHandshakeException("bad_proof")
        if (!Crypto.verifySignature(identityKey, transcript!!, confirm.optString("signature"))) throw BleHandshakeException("bad_signature")
        return remoteId to BleLinkCipher.forResponder(key!!, id)
    }

    val claimedPeerId: String? get() = peerId
    val currentLinkId: String? get() = linkId
}

/** Initiator side (the Mac). Here for JVM tests of the responder and the cross-platform vectors. */
internal class BleInitiatorHandshake(
    private val local: BleIdentity,
    private val trustedKey: (String) -> String?,
    val linkId: String = UUID.randomUUID().toString(),
) {
    private val pair = Crypto.generateKeyPair()
    private val eph = Crypto.encodePublicKey(pair)

    fun offer(): JSONObject = JSONObject()
        .put("k", "ble.offer").put("v", BleWire.VERSION).put("linkId", linkId).put("deviceId", local.deviceId).put("publicKey", eph)

    /** ble.confirm and the channel, once the responder proved it is a trusted device. */
    fun onAnswer(answer: JSONObject): Triple<String, JSONObject, BleLinkCipher> {
        if (answer.optString("k") != "ble.answer" || answer.optInt("v") != BleWire.VERSION || answer.optString("linkId") != linkId) {
            throw BleHandshakeException("bad_answer")
        }
        val remoteId = answer.optString("deviceId").takeIf(::isUuid) ?: throw BleHandshakeException("bad_answer")
        val pinned = trustedKey(remoteId) ?: throw BleHandshakeException("not_trusted")
        val identityKey = answer.optString("identityKey")
        if (identityKey != pinned) throw BleHandshakeException("identity_mismatch")
        val remoteEph = answer.optString("publicKey")
        val material = runCatching { Crypto.pairingMaterial(pair, remoteEph, linkId) }.getOrNull() ?: throw BleHandshakeException("bad_answer")
        if (!Crypto.verifyConfirmationProof(material.key, linkId, remoteId, identityKey, answer.optString("proof"))) throw BleHandshakeException("bad_proof")
        val t = BleWire.transcript(linkId, local.deviceId, remoteId, eph, remoteEph)
        if (!Crypto.verifySignature(identityKey, t, answer.optString("signature"))) throw BleHandshakeException("bad_signature")
        val ownKey = local.identityKey() ?: throw BleHandshakeException("identity_unavailable")
        val signature = local.sign(t) ?: throw BleHandshakeException("identity_unavailable")
        val confirm = JSONObject()
            .put("k", "ble.confirm").put("linkId", linkId).put("deviceId", local.deviceId).put("identityKey", ownKey)
            .put("proof", Crypto.confirmationProof(material.key, linkId, local.deviceId, ownKey))
            .put("signature", signature)
        return Triple(remoteId, confirm, BleLinkCipher.forInitiator(material.key, linkId))
    }
}

private fun isUuid(value: String): Boolean = value.length == 36 && runCatching { UUID.fromString(value) }.isSuccess
