package dev.bridgey.android

import org.json.JSONException
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test

class MessageTest {
    @Test fun `every field survives a round trip`() {
        val message = Message("files.chunk", "s", "dev", "Phone", "m", "t", 7, "ok", "AAEC")
        assertEquals(message, Message.decode(message.encode()))
    }

    @Test fun `only the fields that are set are written`() {
        val json = JSONObject(Message("heartbeat.ping", "s").encode())
        assertEquals(setOf("kind", "sessionId"), json.keys().asSequence().toSet())
    }

    @Test fun `a sequence of zero is written`() {
        assertEquals(0L, JSONObject(Message("k", "s", sequence = 0).encode()).getLong("sequence"))
    }

    @Test fun `empty optional fields read as missing`() {
        val message = Message.decode("""{"kind":"k","sessionId":"s","messageId":"","payload":""}""")
        assertNull(message.messageId)
        assertNull(message.payload)
    }

    @Test fun `kind and session are required`() {
        assertThrows(JSONException::class.java) { Message.decode("""{"sessionId":"s"}""") }
        assertThrows(JSONException::class.java) { Message.decode("""{"kind":"k"}""") }
        assertThrows(JSONException::class.java) { Message.decode("not json") }
    }

    @Test fun `a feature message carries its payload as base64 and opens again`() {
        val message = plainFeatureMessage("k", byteArrayOf(1, 2, 3), "s", transferId = "t", sequence = 4)
        assertEquals("t", message.transferId)
        assertEquals(4L, message.sequence)
        assertFalse(message.messageId.isNullOrEmpty())
        assertArrayEquals(byteArrayOf(1, 2, 3), openPlainPayload(message))
    }

    @Test fun `a payload that is not base64 does not open`() {
        assertNull(openPlainPayload(Message("k", "s", payload = "***")))
        assertNull(openPlainPayload(Message("k", "s")))
    }
}
