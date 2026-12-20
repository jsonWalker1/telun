package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test
import java.io.ByteArrayInputStream
import java.nio.charset.CharacterCodingException

class ProtocolLineReaderTest {
    private fun reader(text: String) = ByteArrayInputStream(text.toByteArray())

    @Test fun `lines come one by one and the last one needs no newline`() {
        val input = reader("first\r\nsecond")
        assertEquals("first", input.readProtocolLine())
        assertEquals("second", input.readProtocolLine())
        assertNull(input.readProtocolLine())
    }

    @Test fun `an empty line is a line, the end of the stream is not`() {
        val input = reader("\n")
        assertEquals("", input.readProtocolLine())
        assertNull(input.readProtocolLine())
    }

    @Test fun `a line at the limit passes and one byte more does not`() {
        assertEquals("x".repeat(8), reader("x".repeat(8) + "\n").readProtocolLine(maxBytes = 8))
        assertThrows(ProtocolFrameTooLargeException::class.java) { reader("x".repeat(9)).readProtocolLine(maxBytes = 8) }
    }

    @Test fun `an oversize line fails before its end arrives`() {
        val endless = object : java.io.InputStream() { override fun read() = 'a'.code }
        assertThrows(ProtocolFrameTooLargeException::class.java) { endless.readProtocolLine(maxBytes = 100) }
    }

    @Test fun `bytes that are not UTF-8 are refused`() {
        val input = ByteArrayInputStream(byteArrayOf(0xC3.toByte(), 0x28, '\n'.code.toByte()))
        assertThrows(CharacterCodingException::class.java) { input.readProtocolLine() }
    }

    @Test fun `multi-byte text survives`() {
        assertEquals("Čeština ✓", reader("Čeština ✓\n").readProtocolLine())
    }
}
