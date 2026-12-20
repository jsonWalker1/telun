package dev.bridgey.android

import org.json.JSONObject
import java.util.UUID

/** One line of the session protocol: what it is, which session it belongs to, and an optional base64 payload. */
internal data class Message(
    val kind: String,
    val sessionId: String,
    val deviceId: String? = null,
    val deviceName: String? = null,
    val messageId: String? = null,
    val transferId: String? = null,
    val sequence: Long? = null,
    val status: String? = null,
    /** The feature payload, base64, carried as is: the TLS session protects it (the V1 per-message AES-GCM is gone, TLS step 5). */
    val payload: String? = null,
) {
    /** Only the fields that are set are written. */
    fun encode(): String {
        val json = JSONObject().put("kind", kind).put("sessionId", sessionId)
        for ((name, value) in listOf("deviceId" to deviceId, "deviceName" to deviceName, "messageId" to messageId,
                                     "transferId" to transferId, "status" to status, "payload" to payload)) {
            if (value != null) json.put(name, value)
        }
        sequence?.let { json.put("sequence", it) }
        return json.toString()
    }

    companion object {
        /** `kind` and `sessionId` are required; an optional field that is missing or empty is null. Throws on anything else. */
        fun decode(line: String): Message {
            val json = JSONObject(line)
            fun text(name: String) = json.optString(name).takeIf(String::isNotEmpty)
            return Message(
                kind = json.getString("kind"),
                sessionId = json.getString("sessionId"),
                deviceId = text("deviceId"),
                deviceName = text("deviceName"),
                messageId = text("messageId"),
                transferId = text("transferId"),
                sequence = if (json.has("sequence")) json.getLong("sequence") else null,
                status = text("status"),
                payload = text("payload"),
            )
        }
    }
}

/** An outgoing feature payload as a message: carried as is (TLS protects it). */
internal fun plainFeatureMessage(kind: String, payload: ByteArray, sessionId: String, messageId: String = UUID.randomUUID().toString(),
                                 transferId: String? = null, sequence: Long? = null): Message =
    Message(kind = kind, sessionId = sessionId, messageId = messageId, transferId = transferId, sequence = sequence,
            payload = java.util.Base64.getEncoder().encodeToString(payload))

/** TLS STEP 3: the payload of a message received on an authenticated TLS session; null without a valid `payload`. */
internal fun openPlainPayload(message: Message): ByteArray? =
    message.payload?.let { runCatching { java.util.Base64.getDecoder().decode(it) }.getOrNull() }
