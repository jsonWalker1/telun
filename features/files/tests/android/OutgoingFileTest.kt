package dev.bridgey.android

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.security.MessageDigest

class OutgoingFileTest {
    private fun hash(bytes: ByteArray) =
        java.util.Base64.getEncoder().encodeToString(MessageDigest.getInstance("SHA-256").digest(bytes))

    private val clock: () -> Long = { 0L }

    @Test fun `the hash is the base64 SHA-256 of all bytes`() = runBlocking {
        val data = ByteArray(OutgoingFile.CHUNK_SIZE * 2 + 7) { it.toByte() }
        assertEquals(hash(data), OutgoingFile.sha256(ByteArrayInputStream(data)))
    }

    @Test fun `the offer body carries what the receiver checks`() {
        val body = JSONObject(String(OutgoingFile.offerPayload("t", "a.txt", "text/plain", 5, "h")))
        assertEquals("t", body.getString("transferId"))
        assertEquals("a.txt", body.getString("name"))
        assertEquals(5L, body.getLong("size"))
        assertEquals("h", body.getString("sha256"))
        assertTrue(!body.has("assetKey"))
    }

    @Test fun `a photo sync offer names its asset`() {
        val body = JSONObject(String(OutgoingFile.offerPayload("t", "a.jpg", "image/jpeg", 5, "h", assetKey = "k")))
        assertEquals("k", body.getString("assetKey"))
    }

    @Test fun `the completion body repeats the hash`() {
        val body = JSONObject(String(OutgoingFile.completionPayload("t", "h")))
        assertEquals("t", body.getString("transferId"))
        assertEquals("h", body.getString("sha256"))
    }

    @Test fun `chunks go out in sequence and add up to the file`() = runBlocking {
        val data = ByteArray(OutgoingFile.CHUNK_SIZE * 2 + 5) { (it % 251).toByte() }
        val sent = mutableListOf<Message>()
        val total = OutgoingFile.streamChunks(ByteArrayInputStream(data), "s", "t", TransferProgress(data.size.toLong(), clock), {}) {
            sent += it
            true
        }
        assertEquals(data.size.toLong(), total)
        assertEquals(listOf<Long?>(0, 1, 2), sent.map { it.sequence })
        assertTrue(sent.all { it.kind == "files.chunk" && it.transferId == "t" && it.sessionId == "s" })
        assertEquals(data.toList(), sent.flatMap { openPlainPayload(it)!!.toList() })
    }

    @Test fun `a refused chunk ends the stream`() {
        assertThrows(IllegalStateException::class.java) {
            runBlocking {
                OutgoingFile.streamChunks(ByteArrayInputStream(ByteArray(10)), "s", "t", TransferProgress(10, clock), {}) { false }
            }
        }
    }

    @Test fun `progress is reported when due`() = runBlocking {
        val lines = mutableListOf<String>()
        OutgoingFile.streamChunks(ByteArrayInputStream(ByteArray(10)), "s", "t", TransferProgress(10, clock), { lines += it }) { true }
        assertTrue("the last chunk completes the transfer, so a line is due", lines.isNotEmpty())
    }

    @Test fun `an empty file sends no chunks`() = runBlocking {
        var calls = 0
        assertEquals(0L, OutgoingFile.streamChunks(ByteArrayInputStream(ByteArray(0)), "s", "t", TransferProgress(0, clock), {}) { calls++; true })
        assertEquals(0, calls)
    }
}
