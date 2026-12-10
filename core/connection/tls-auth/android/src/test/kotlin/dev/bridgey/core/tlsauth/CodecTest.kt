package dev.bridgey.core.tlsauth

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test
import kotlin.random.Random

class CodecTest {
    private val cap = 1024

    private fun decodeError(bytes: ByteArray): FrameDecodeError = assertThrows(FrameDecodeException::class.java) { TlsAuthCodec.decode(bytes, cap) }.error

    @Test fun roundTripOfAllFrames() {
        val frames = listOf(TlsAuthFrame.Hello(1, "phone-1", "mac-1"), TlsAuthFrame.AuthAcceptor(byteArrayOf(1, 2, 3)), TlsAuthFrame.AuthDialer(ByteArray(70) { 9 }), TlsAuthFrame.Ok)
        for (frame in frames) {
            val r = TlsAuthCodec.decode(TlsAuthCodec.encode(frame), cap)!!
            assertEquals(frame, r.frame); assertEquals(0, r.rest.size)
        }
    }

    @Test fun incompleteInputNeedsMoreBytes() {
        val full = TlsAuthCodec.encode(TlsAuthFrame.AuthDialer(ByteArray(40) { 1 }))
        for (cut in listOf(0, 1, 3, 4, 5, full.size - 1)) assertNull("cut at $cut", TlsAuthCodec.decode(full.copyOf(cut), cap))
    }

    @Test fun surplusBytesAreReturnedNotSwallowed() {
        val r = TlsAuthCodec.decode(TlsAuthCodec.encode(TlsAuthFrame.Ok) + byteArrayOf(-86, -69, -52), cap)!!
        assertEquals(TlsAuthFrame.Ok, r.frame)
        assertArrayEquals(byteArrayOf(-86, -69, -52), r.rest)
    }

    @Test fun twoFramesInOneBufferDecodeInOrder() {
        val first = TlsAuthCodec.decode(TlsAuthCodec.encode(TlsAuthFrame.AuthAcceptor(byteArrayOf(7))) + TlsAuthCodec.encode(TlsAuthFrame.Ok), cap)!!
        assertEquals(TlsAuthFrame.AuthAcceptor(byteArrayOf(7)), first.frame)
        assertEquals(TlsAuthFrame.Ok, TlsAuthCodec.decode(first.rest, cap)!!.frame)
    }

    @Test fun oversizeFrameIsRejectedBeforeItIsBuffered() {
        assertEquals(FrameDecodeError.OVERSIZE, decodeError(byteArrayOf(0, 0, -1, -1, 2)))
        assertEquals(FrameDecodeError.OVERSIZE, decodeError(byteArrayOf(0, 0, 4, 2, 3) + ByteArray(1025)))   // body of cap + 1
    }

    @Test fun zeroLengthUnknownTypeAndApplicationFramesAreRejected() {
        assertEquals(FrameDecodeError.MALFORMED, decodeError(byteArrayOf(0, 0, 0, 0)))
        assertEquals(FrameDecodeError.UNKNOWN_TYPE, decodeError(byteArrayOf(0, 0, 0, 1, 0x7F)))
        assertEquals(FrameDecodeError.UNKNOWN_TYPE, decodeError(byteArrayOf(0, 0, 0, 5, 0x10, 1, 2, 3, 4)))
    }

    @Test fun okWithABodyIsMalformed() { assertEquals(FrameDecodeError.MALFORMED, decodeError(byteArrayOf(0, 0, 0, 2, 4, -1))) }

    @Test fun helloValidationIsStrict() {
        fun decode(body: List<Int>) = TlsAuthCodec.decode(byteArrayOf(0, 0, 0, (body.size + 1).toByte(), 1) + body.map { it.toByte() }.toByteArray(), cap)
        assertThrows(FrameDecodeException::class.java) { decode(listOf(1, 0, 3, 0x61, 0x62)) }                      // truncated id
        assertThrows(FrameDecodeException::class.java) { decode(listOf(1, 0, 0, 0, 1, 0x62)) }                      // empty dialer id
        assertThrows(FrameDecodeException::class.java) { decode(listOf(1, 0, 1, 0x20, 0, 1, 0x62)) }                // space is not allowed
        assertThrows(FrameDecodeException::class.java) { decode(listOf(1, 0, 1, 0x61, 0, 1, 0x62, 0xFF)) }          // trailing bytes in the body
        assertNotNull(decode(listOf(1, 0, 1, 0x61, 0, 1, 0x62)))
        val long = List(129) { 0x61 }
        assertThrows(FrameDecodeException::class.java) { decode(listOf(1, 0, 129) + long + listOf(0, 1, 0x62)) }   // an id longer than the cap
    }

    @Test fun randomBuffersNeverCrashOtherThanWithADecodeException() {
        val random = Random(7)
        repeat(2000) {
            val bytes = random.nextBytes(random.nextInt(0, 65))
            try { TlsAuthCodec.decode(bytes, cap) } catch (_: FrameDecodeException) { /* the only permitted failure */ }
        }
    }
}
