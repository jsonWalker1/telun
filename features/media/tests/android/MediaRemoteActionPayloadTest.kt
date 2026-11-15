package dev.bridgey.android

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

/** P5: media.remote.action is validated the same way whether it came over TCP or over BLE. */
class MediaRemoteActionPayloadTest {
    private val id = "6f1c2c4e-8b1a-4d1e-9a5b-0c3d2e1f4a5b"
    private fun bytes(json: JSONObject) = json.toString().toByteArray(Charsets.UTF_8)

    @Test fun aValidActionIsParsedWithItsRequestId() {
        val parsed = parseMediaRemoteAction(bytes(JSONObject().put("version", 1).put("requestId", id).put("action", "play")))
        assertNotNull(parsed)
        assertEquals(id, parsed!!.second)
        assertEquals("play", parsed.first.optString("action"))
    }

    @Test fun aWrongVersionIsRejected() {
        assertNull(parseMediaRemoteAction(bytes(JSONObject().put("version", 2).put("requestId", id))))
        assertNull(parseMediaRemoteAction(bytes(JSONObject().put("requestId", id))))
    }

    @Test fun aMissingOrNonUuidRequestIdIsRejected() {
        assertNull(parseMediaRemoteAction(bytes(JSONObject().put("version", 1))))
        assertNull(parseMediaRemoteAction(bytes(JSONObject().put("version", 1).put("requestId", "not-a-uuid"))))
        assertNull(parseMediaRemoteAction(bytes(JSONObject().put("version", 1).put("requestId", "1-1-1-1-1"))))
        assertNull(parseMediaRemoteAction(bytes(JSONObject().put("version", 1).put("requestId", "{$id}"))))
        assertNull(parseMediaRemoteAction(bytes(JSONObject().put("version", 1).put("requestId", "$id "))))
        val upperId = id.uppercase()
        val parsedUpper = parseMediaRemoteAction(bytes(JSONObject().put("version", 1).put("requestId", upperId)))
        assertNotNull(parsedUpper)
        assertEquals("one idempotency key per UUID, whatever its case", id, parsedUpper!!.second)
    }

    @Test fun notJsonIsRejected() {
        assertNull(parseMediaRemoteAction("play".toByteArray()))
        assertNull(parseMediaRemoteAction(ByteArray(0)))
    }

    @Test fun anOversizedActionIsRejectedEvenWhenOtherwiseValid() {
        val big = JSONObject().put("version", 1).put("requestId", id).put("pad", "x".repeat(MEDIA_REMOTE_ACTION_MAX_BYTES))
        assertNull(parseMediaRemoteAction(bytes(big)))
    }

    @Test fun exactlyTheLimitIsStillAccepted() {
        val base = JSONObject().put("version", 1).put("requestId", id).put("pad", "")
        val pad = "x".repeat(MEDIA_REMOTE_ACTION_MAX_BYTES - bytes(base).size)
        val atLimit = bytes(base.put("pad", pad))
        assertEquals(MEDIA_REMOTE_ACTION_MAX_BYTES, atLimit.size)
        assertNotNull(parseMediaRemoteAction(atLimit))
    }
}
