package dev.bridgey.core.tlsauth

import java.security.KeyFactory
import java.security.MessageDigest
import java.security.Signature
import java.security.spec.X509EncodedKeySpec

// wire.md draft 2: frames and the signed context. Strict decoding; surplus bytes are returned, never swallowed.

internal enum class Role(val wireName: String) { DIALER("dialer"), ACCEPTOR("acceptor") }

internal sealed interface TlsAuthFrame {
    data class Hello(val version: Int, val dialerId: String, val acceptorId: String) : TlsAuthFrame
    class AuthAcceptor(val signature: ByteArray) : TlsAuthFrame {
        override fun equals(other: Any?) = other is AuthAcceptor && other.signature.contentEquals(signature)
        override fun hashCode() = signature.contentHashCode()
    }
    class AuthDialer(val signature: ByteArray) : TlsAuthFrame {
        override fun equals(other: Any?) = other is AuthDialer && other.signature.contentEquals(signature)
        override fun hashCode() = signature.contentHashCode()
    }
    object Ok : TlsAuthFrame
}

internal enum class FrameDecodeError { OVERSIZE, TRUNCATED, MALFORMED, UNKNOWN_TYPE }
internal class FrameDecodeException(val error: FrameDecodeError) : Exception(error.name)
internal class DecodeResult(val frame: TlsAuthFrame, val rest: ByteArray)

internal object TlsAuthCodec {
    const val MAX_IDENTIFIER_BYTES = 128
    const val MAX_SIGNATURE_BYTES = 80

    private fun put16(n: Int) = byteArrayOf((n shr 8).toByte(), n.toByte())
    private fun identifierIsValid(b: ByteArray) = b.isNotEmpty() && b.size <= MAX_IDENTIFIER_BYTES && b.all { val v = it.toInt() and 0xFF; v in 0x21..0x7E }

    fun encode(frame: TlsAuthFrame): ByteArray {
        val type: Int; val body: ByteArray
        when (frame) {
            is TlsAuthFrame.Hello -> { type = 1; val d = frame.dialerId.toByteArray(); val a = frame.acceptorId.toByteArray(); body = byteArrayOf(frame.version.toByte()) + put16(d.size) + d + put16(a.size) + a }
            is TlsAuthFrame.AuthAcceptor -> { type = 2; body = frame.signature }
            is TlsAuthFrame.AuthDialer -> { type = 3; body = frame.signature }
            TlsAuthFrame.Ok -> { type = 4; body = ByteArray(0) }
        }
        val length = body.size + 1
        return byteArrayOf((length shr 24).toByte(), (length shr 16).toByte(), (length shr 8).toByte(), length.toByte(), type.toByte()) + body
    }

    /** null = more bytes needed. Otherwise the frame and everything behind it. */
    fun decode(buffer: ByteArray, cap: Int): DecodeResult? {
        if (buffer.size < 4) return null
        val length = ((buffer[0].toInt() and 0xFF) shl 24) or ((buffer[1].toInt() and 0xFF) shl 16) or ((buffer[2].toInt() and 0xFF) shl 8) or (buffer[3].toInt() and 0xFF)
        if (length == 0) throw FrameDecodeException(FrameDecodeError.MALFORMED)
        if (length < 0 || length - 1 > cap) throw FrameDecodeException(FrameDecodeError.OVERSIZE)
        if (buffer.size >= 5 && (buffer[4].toInt() and 0xFF) !in 1..4) throw FrameDecodeException(FrameDecodeError.UNKNOWN_TYPE)
        if (buffer.size < 4 + length) return null
        val type = buffer[4].toInt() and 0xFF
        val body = buffer.copyOfRange(5, 4 + length)
        val frame: TlsAuthFrame = when (type) {
            1 -> decodeHello(body)
            2, 3 -> {
                if (body.size !in 1..MAX_SIGNATURE_BYTES) throw FrameDecodeException(FrameDecodeError.MALFORMED)
                if (type == 2) TlsAuthFrame.AuthAcceptor(body) else TlsAuthFrame.AuthDialer(body)
            }
            else -> { if (body.isNotEmpty()) throw FrameDecodeException(FrameDecodeError.MALFORMED); TlsAuthFrame.Ok }
        }
        return DecodeResult(frame, buffer.copyOfRange(4 + length, buffer.size))
    }

    private fun decodeHello(body: ByteArray): TlsAuthFrame.Hello {
        var cursor = 0
        fun take(n: Int): ByteArray { if (n < 0 || body.size - cursor < n) throw FrameDecodeException(FrameDecodeError.MALFORMED); return body.copyOfRange(cursor, cursor + n).also { cursor += n } }
        val version = take(1)[0].toInt() and 0xFF
        fun identifier(): String {
            val l = take(2); val bytes = take(((l[0].toInt() and 0xFF) shl 8) or (l[1].toInt() and 0xFF))
            if (!identifierIsValid(bytes)) throw FrameDecodeException(FrameDecodeError.MALFORMED)
            return String(bytes, Charsets.UTF_8)
        }
        val dialer = identifier(); val acceptor = identifier()
        if (cursor != body.size) throw FrameDecodeException(FrameDecodeError.MALFORMED)
        return TlsAuthFrame.Hello(version, dialer, acceptor)
    }
}

/** wire.md section 5. The bytes are identical to docs/architecture/security/tls13/vectors/tls-auth-v3.json. */
internal object TlsAuthContext {
    private fun l(d: ByteArray) = byteArrayOf((d.size shr 24).toByte(), (d.size shr 16).toByte(), (d.size shr 8).toByte(), d.size.toByte()) + d
    private fun h(d: ByteArray) = MessageDigest.getInstance("SHA-256").digest(d)

    fun bytes(role: Role, version: Int, purpose: Int, dialerId: String, acceptorId: String, dialerLeaf: ByteArray, acceptorLeaf: ByteArray,
              dialerIdentity: ByteArray, acceptorIdentity: ByteArray, exporter: ByteArray): ByteArray =
        l("telun-tls-auth-v1".toByteArray()) + l(byteArrayOf(version.toByte())) + l(byteArrayOf(purpose.toByte())) + l(role.wireName.toByteArray()) + l(dialerId.toByteArray()) + l(acceptorId.toByteArray()) +
            l(h(dialerLeaf)) + l(h(acceptorLeaf)) + l(h(dialerIdentity)) + l(h(acceptorIdentity)) + l(exporter)
}

/** ECDSA P-256 / SHA-256 over DER signatures. Invalid keys or signatures verify as false. */
internal object P256Verifier {
    private val spkiHeader = byteArrayOf(0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2A, 0x86.toByte(), 0x48, 0xCE.toByte(), 0x3D, 0x02, 0x01, 0x06, 0x08, 0x2A, 0x86.toByte(), 0x48,
        0xCE.toByte(), 0x3D, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00)

    fun verify(publicKey: ByteArray, message: ByteArray, derSignature: ByteArray): Boolean = runCatching {
        if (publicKey.size != 65 || publicKey[0] != 4.toByte()) return false
        val key = KeyFactory.getInstance("EC").generatePublic(X509EncodedKeySpec(spkiHeader + publicKey))
        Signature.getInstance("SHA256withECDSA").apply { initVerify(key); update(message) }.verify(derSignature)
    }.getOrDefault(false)
}
