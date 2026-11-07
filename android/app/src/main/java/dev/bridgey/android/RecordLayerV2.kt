package dev.bridgey.android

import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

// RECORD LAYER V2 (Security v2 P1) - pure crypto on bytes, no transport. Specification:
// protocol/record-layer-v2.md. TLS 1.3 record protection (RFC 8446 §5.2, §5.3, §7.1, §7.3) on the
// JCA: per-direction key and IV from HKDF-Expand-Label, nonce = IV XOR sequence, the header as
// additional data, a strict implicit sequence. Not wired to any transport yet: the traffic secret
// comes from a handshake v2 that still needs human cryptographic review.
// Byte-identical port of macos/.../RecordLayerV2.swift (shared vectors: protocol/test-vectors/record-v2.properties).

internal object RecordLayerV2 {
    const val VERSION: Byte = 2
    const val HEADER_BYTES = 7
    const val TAG_BYTES = 16
    const val SESSION_ID_BYTES = 16
    const val LABEL_PREFIX = "bridgey2 "
    /** Records per direction and channel instance before the session must close (no rekey). */
    const val DEFAULT_RECORD_LIMIT = 1L shl 24
    /** Fits the 65,536-byte TCP line limit after framing. */
    const val DEFAULT_MAX_PLAINTEXT = 65_000

    enum class Channel(val wire: Byte, val label: String) {
        CONTROL(1, "ctl"), INPUT(2, "input"), VIDEO(3, "video"), BLE(4, "ble"),
    }

    /** This device's role in the handshake that produced the traffic secret (never its platform). */
    enum class Role(val wire: Byte) {
        INITIATOR(0), RESPONDER(1);

        /** The direction of the records this role sends. */
        val sendDirection: Direction get() = if (this == INITIATOR) Direction.I2R else Direction.R2I
        val receiveDirection: Direction get() = if (this == INITIATOR) Direction.R2I else Direction.I2R
    }

    enum class Direction(val wire: Byte, val label: String) { I2R(0, "i2r"), R2I(1, "r2i") }

    enum class Failure {
        /** The traffic secret or an instance has the wrong size. */
        INVALID_INPUT,
        /** The same (channel, instance) was already derived from this traffic secret. */
        INSTANCE_REUSED,
        /** A plaintext over the channel's limit (nothing was sealed, no sequence used). */
        TOO_LARGE,
        /** The record limit of this direction is reached: the session must close. */
        LIMIT_REACHED,
        /** A record that is not the next authentic one. The opener is closed from now on. */
        REJECTED,
        /** The opener failed before; nothing is accepted any more. */
        CLOSED,
    }

    class RecordException(val failure: Failure) : Exception(failure.name)

    /** Instance encodings (protocol/record-layer-v2.md "Channel instance"). */
    object Instance {
        val CONTROL: ByteArray get() = byteArrayOf(0)

        /** An input/video channel: the opener's role and its strictly increasing counter. */
        fun counter(opener: Role, value: Long): ByteArray = byteArrayOf(opener.wire) + bigEndian(value)

        /** A BLE link: the 16 bytes of its linkId. */
        fun bleLink(linkId: String): ByteArray? = runCatching { ChannelSecurity.uuidToBytes(linkId) }.getOrNull()
    }

    /**
     * RFC 8446 §7.1 HKDF-Expand-Label with Bridgey's own prefix (the prefix is a parameter only so
     * the RFC 8448 trace can be checked).
     */
    fun expandLabel(secret: ByteArray, label: String, context: ByteArray, length: Int, prefix: String = LABEL_PREFIX): ByteArray {
        val fullLabel = (prefix + label).toByteArray(Charsets.UTF_8)
        require(fullLabel.size <= 255 && context.size <= 255 && length <= 255 * 32)
        val info = byteArrayOf((length ushr 8).toByte(), length.toByte(), fullLabel.size.toByte()) +
            fullLabel + byteArrayOf(context.size.toByte()) + context
        // HKDF-Expand (RFC 5869 §2.3): T(i) = HMAC(PRK, T(i-1) || info || i).
        val mac = Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(secret, "HmacSHA256")) }
        val output = java.io.ByteArrayOutputStream()
        var block = ByteArray(0)
        var counter = 1
        while (output.size() < length) {
            mac.update(block)
            mac.update(info)
            mac.update(counter.toByte())
            block = mac.doFinal()
            output.write(block)
            counter++
        }
        return output.toByteArray().copyOf(length)
    }

    fun bigEndian(value: Long): ByteArray = ByteArray(8) { i -> (value ushr (56 - 8 * i)).toByte() }

    fun header(channel: Channel, direction: Direction, length: Int): ByteArray = byteArrayOf(
        VERSION, channel.wire, direction.wire,
        (length ushr 24).toByte(), (length ushr 16).toByte(), (length ushr 8).toByte(), length.toByte(),
    )

    internal fun nonce(iv: ByteArray, sequence: Long): ByteArray {
        val nonce = iv.copyOf()
        val sequenceBytes = bigEndian(sequence)
        for (i in 0 until 8) nonce[4 + i] = (nonce[4 + i].toInt() xor sequenceBytes[i].toInt()).toByte()
        return nonce
    }
}

/** The write key and IV of one direction of one channel instance. */
internal class RecordDirectionKeys(val key: ByteArray, val iv: ByteArray)

/**
 * Everything derived from one traffic secret. Hands out each (channel, instance) only once, so no
 * key and nonce pair can repeat when a channel is reopened inside the same session.
 */
internal class RecordKeySchedule(trafficSecret: ByteArray) {
    private val secret: ByteArray
    val sessionId: ByteArray
    private val usedInstances = HashSet<String>()

    init {
        if (trafficSecret.size != 32) throw RecordLayerV2.RecordException(RecordLayerV2.Failure.INVALID_INPUT)
        secret = trafficSecret.copyOf()
        sessionId = RecordLayerV2.expandLabel(secret, "sid", ByteArray(0), RecordLayerV2.SESSION_ID_BYTES)
    }

    /** Key material of one direction; derivation only (tests and vectors). Does not reserve the instance. */
    fun directionKeys(channel: RecordLayerV2.Channel, instance: ByteArray, direction: RecordLayerV2.Direction): RecordDirectionKeys {
        val directionSecret = RecordLayerV2.expandLabel(secret, "${channel.label} ${direction.label}", instance, 32)
        return RecordDirectionKeys(
            key = RecordLayerV2.expandLabel(directionSecret, "key", ByteArray(0), 32),
            iv = RecordLayerV2.expandLabel(directionSecret, "iv", ByteArray(0), 12),
        )
    }

    /**
     * The sealer and opener of a new channel instance. Throws INSTANCE_REUSED for an instance this
     * schedule already handed out (in either role).
     */
    fun open(
        channel: RecordLayerV2.Channel,
        instance: ByteArray,
        role: RecordLayerV2.Role,
        maxPlaintext: Int = RecordLayerV2.DEFAULT_MAX_PLAINTEXT,
        recordLimit: Long = RecordLayerV2.DEFAULT_RECORD_LIMIT,
    ): Pair<RecordSealer, RecordOpener> {
        if (instance.size !in 1..32 || maxPlaintext !in 0..RecordLayerV2.DEFAULT_MAX_PLAINTEXT ||
            recordLimit !in 1..RecordLayerV2.DEFAULT_RECORD_LIMIT
        ) throw RecordLayerV2.RecordException(RecordLayerV2.Failure.INVALID_INPUT)
        val reservation = channel.wire.toString() + ":" + instance.joinToString("") { "%02x".format(it) }
        val inserted = synchronized(usedInstances) { usedInstances.add(reservation) }
        if (!inserted) throw RecordLayerV2.RecordException(RecordLayerV2.Failure.INSTANCE_REUSED)
        val send = role.sendDirection
        val receive = role.receiveDirection
        return RecordSealer(directionKeys(channel, instance, send), channel, send, sessionId, maxPlaintext, recordLimit) to
            RecordOpener(directionKeys(channel, instance, receive), channel, receive, sessionId, maxPlaintext, recordLimit)
    }
}

/** Seals the records of one direction. The sequence is consumed only by a record that was produced. */
internal class RecordSealer(
    keys: RecordDirectionKeys,
    private val channel: RecordLayerV2.Channel,
    private val direction: RecordLayerV2.Direction,
    private val sessionId: ByteArray,
    private val maxPlaintext: Int,
    private val recordLimit: Long,
) {
    private val key = SecretKeySpec(keys.key, "AES")
    private val iv = keys.iv
    private var sequence = 0L

    @get:Synchronized val nextSequence: Long get() = sequence

    @Synchronized fun seal(plaintext: ByteArray): ByteArray {
        if (plaintext.size > maxPlaintext) throw RecordLayerV2.RecordException(RecordLayerV2.Failure.TOO_LARGE)
        if (sequence >= recordLimit) throw RecordLayerV2.RecordException(RecordLayerV2.Failure.LIMIT_REACHED)
        val header = RecordLayerV2.header(channel, direction, plaintext.size + RecordLayerV2.TAG_BYTES)
        // The nonce is built outside apply {}: there `iv` would resolve to Cipher.getIV().
        val nonce = RecordLayerV2.nonce(iv, sequence)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply {
            init(Cipher.ENCRYPT_MODE, key, GCMParameterSpec(128, nonce))
            updateAAD(header + sessionId)
        }
        val sealed = cipher.doFinal(plaintext)
        sequence++
        return header + sealed
    }
}

/** Opens the records of one direction, strictly in order. Any failure closes it for good. */
internal class RecordOpener(
    keys: RecordDirectionKeys,
    private val channel: RecordLayerV2.Channel,
    private val direction: RecordLayerV2.Direction,
    private val sessionId: ByteArray,
    private val maxPlaintext: Int,
    private val recordLimit: Long,
) {
    private val key = SecretKeySpec(keys.key, "AES")
    private val iv = keys.iv
    private var sequence = 0L

    @get:Synchronized var isClosed = false
        private set

    @Synchronized fun open(record: ByteArray): ByteArray {
        if (isClosed) throw RecordLayerV2.RecordException(RecordLayerV2.Failure.CLOSED)
        if (sequence >= recordLimit) {
            isClosed = true
            throw RecordLayerV2.RecordException(RecordLayerV2.Failure.LIMIT_REACHED)
        }
        val plaintext = authentic(record)
        if (plaintext == null) {
            isClosed = true
            throw RecordLayerV2.RecordException(RecordLayerV2.Failure.REJECTED)
        }
        sequence++
        return plaintext
    }

    private fun authentic(record: ByteArray): ByteArray? {
        if (record.size < RecordLayerV2.HEADER_BYTES + RecordLayerV2.TAG_BYTES) return null
        val length = ((record[3].toInt() and 0xff) shl 24) or ((record[4].toInt() and 0xff) shl 16) or
            ((record[5].toInt() and 0xff) shl 8) or (record[6].toInt() and 0xff)
        if (record[0] != RecordLayerV2.VERSION || record[1] != channel.wire || record[2] != direction.wire) return null
        if (length != record.size - RecordLayerV2.HEADER_BYTES || length > maxPlaintext + RecordLayerV2.TAG_BYTES) return null
        val nonce = RecordLayerV2.nonce(iv, sequence) // outside apply {}, see RecordSealer.seal
        return runCatching {
            Cipher.getInstance("AES/GCM/NoPadding").apply {
                init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, nonce))
                updateAAD(record.copyOfRange(0, RecordLayerV2.HEADER_BYTES) + sessionId)
            }.doFinal(record, RecordLayerV2.HEADER_BYTES, record.size - RecordLayerV2.HEADER_BYTES)
        }.getOrNull()
    }
}
