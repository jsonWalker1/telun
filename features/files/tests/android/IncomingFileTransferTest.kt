package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.security.MessageDigest

class IncomingFileTransferTest {
    private class FakeSink(val failOnCommit: Boolean = false) : ReceiveSink {
        val written = java.io.ByteArrayOutputStream()
        var committed = false
        var discarded = 0
        override fun write(bytes: ByteArray) = written.write(bytes)
        override fun commit(): String {
            if (failOnCommit) throw IllegalStateException("disk")
            committed = true
            return "content://saved"
        }
        override fun discard() { discarded++ }
    }

    private val clock: () -> Long = { 0L }

    private fun hash(bytes: ByteArray) =
        java.util.Base64.getEncoder().encodeToString(MessageDigest.getInstance("SHA-256").digest(bytes))

    private fun offer(data: ByteArray, name: String = "a.txt") =
        IncomingFileOffer("t", name, "text/plain", data.size.toLong(), hash(data))

    @Test fun `chunks in order and a matching hash commit the file`() {
        val data = ByteArray(1_000) { it.toByte() }
        val sink = FakeSink()
        val transfer = IncomingFileTransfer(offer(data), sink, clock)
        transfer.append(data.copyOfRange(0, 600), 0)
        transfer.append(data.copyOfRange(600, 1_000), 1)
        assertNotNull(transfer.finish(hash(data)))
        assertTrue(sink.committed)
        assertEquals(data.toList(), sink.written.toByteArray().toList())
    }

    @Test fun `a chunk out of sequence is refused and nothing is written`() {
        val sink = FakeSink()
        val transfer = IncomingFileTransfer(offer(ByteArray(10)), sink, clock)
        assertThrows(IncomingFileException::class.java) { transfer.append(ByteArray(5), 1) }
        assertEquals(0, sink.written.size())
    }

    @Test fun `a chunk over the limit is refused`() {
        val big = ByteArray(IncomingFileTransfer.MAX_CHUNK_BYTES + 1)
        val transfer = IncomingFileTransfer(offer(big), FakeSink(), clock)
        assertThrows(IncomingFileException::class.java) { transfer.append(big, 0) }
    }

    @Test fun `more bytes than offered are refused`() {
        val transfer = IncomingFileTransfer(offer(ByteArray(4)), FakeSink(), clock)
        transfer.append(ByteArray(4), 0)
        assertThrows(IncomingFileException::class.java) { transfer.append(ByteArray(1), 1) }
    }

    @Test fun `a wrong completion hash discards the file`() {
        val data = ByteArray(8)
        val sink = FakeSink()
        val transfer = IncomingFileTransfer(offer(data), sink, clock)
        transfer.append(data, 0)
        assertThrows(IncomingFileException::class.java) { transfer.finish(hash(ByteArray(9))) }
        assertFalse(sink.committed)
        assertEquals(1, sink.discarded)
    }

    @Test fun `a short file is not accepted even with the right hash of the offer`() {
        val data = ByteArray(8)
        val sink = FakeSink()
        val transfer = IncomingFileTransfer(offer(data), sink, clock)
        transfer.append(ByteArray(4), 0)
        assertThrows(IncomingFileException::class.java) { transfer.finish(hash(data)) }
        assertEquals(1, sink.discarded)
    }

    @Test fun `a failed commit leaves nothing behind`() {
        val data = ByteArray(2)
        val sink = FakeSink(failOnCommit = true)
        val transfer = IncomingFileTransfer(offer(data), sink, clock)
        transfer.append(data, 0)
        assertThrows(IllegalStateException::class.java) { transfer.finish(hash(data)) }
        assertEquals(1, sink.discarded)
    }

    @Test fun `cancel discards once and is safe to repeat`() {
        val sink = FakeSink()
        val transfer = IncomingFileTransfer(offer(ByteArray(2)), sink, clock)
        transfer.cancel()
        transfer.cancel()
        assertEquals(1, sink.discarded)
    }

    @Test fun `the name keeps only its leaf and no control characters`() {
        assertEquals("passwd", IncomingFileOffer.safeName("../../etc/passwd"))
        assertEquals("a_b", IncomingFileOffer.safeName("a:b"))
        assertEquals("file", IncomingFileOffer.safeName("   "))
        assertEquals(255, IncomingFileOffer.safeName("x".repeat(400)).length)
    }
}
