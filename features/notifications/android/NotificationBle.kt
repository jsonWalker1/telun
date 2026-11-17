package dev.bridgey.android

import org.json.JSONArray
import org.json.JSONObject

// BLE CONTROL PLANE: notifications over BLE (Android side, decisions only). `notifications.post` and
// `notifications.remove` go through PeerDelivery: the target Mac's TCP session when it has one, else its
// authenticated BLE link. Only the explicitly preferred Mac is a target over its link alone. Sync,
// dismiss, actions and call posts stay on the TCP session; the TCP reconciliation after a reconnect stays
// authoritative. docs/protocol.md "Notifications over BLE".

/** Plaintext sizes a BLE `notifications.post` is padded to, so its length does not reveal the content's. */
internal val BLE_NOTIFICATION_BUCKETS = listOf(1024, 2048, 4096, 8192)

/**
 * The BLE form of a `notifications.post` [payload], or null when it must not go over BLE (not valid
 * JSON, or it does not fit). No icon. A notification loses its actions and audio routes (they need the
 * session); a call (`callType`) keeps them - Answer / Decline / Hang Up may come back over BLE
 * (`notifications.action`, calls only). `text`, then `title`, shortened deterministically until it
 * fits [budget]; then padded with spaces in `pad` (ignored by the Mac) to the next of
 * [BLE_NOTIFICATION_BUCKETS]. No fragmentation.
 */
internal fun bleNotificationPlaintext(payload: ByteArray, budget: Int = BleWire.MAX_MESSAGE_PLAINTEXT): ByteArray? {
    val json = runCatching { JSONObject(String(payload, Charsets.UTF_8)) }.getOrNull() ?: return null
    json.remove("applicationIcon")
    if (!json.has("callType")) {
        json.remove("availableAudioRoutes")
        json.remove("bluetoothRouteName")
        json.put("actions", JSONArray())
    }
    json.put("pad", "")
    fun size() = json.toString().toByteArray(Charsets.UTF_8).size
    for (field in listOf("text", "title")) {
        if (size() <= budget) break
        val original = json.optString(field)
        // The longest prefix that fits (binary search; never splits a surrogate pair).
        var low = 0
        var high = original.length
        while (low < high) {
            val mid = (low + high + 1) / 2
            json.put(field, prefix(original, mid))
            if (size() <= budget) low = mid else high = mid - 1
        }
        json.put(field, prefix(original, low))
    }
    val unpadded = size()
    if (unpadded > budget || (json.optString("title").isEmpty() && json.optString("text").isEmpty())) return null
    val bucket = BLE_NOTIFICATION_BUCKETS.firstOrNull { it >= unpadded }?.coerceAtMost(budget) ?: budget
    json.put("pad", " ".repeat(bucket - unpadded))
    return json.toString().toByteArray(Charsets.UTF_8)
}

private fun prefix(value: String, length: Int): String {
    val cut = value.take(length)
    return if (cut.isNotEmpty() && cut.last().isHighSurrogate()) cut.dropLast(1) else cut
}

/**
 * The Mac that may receive notifications over its BLE link alone: the explicitly [preferredDeviceId],
 * only while it has no session here ([sessions]), has an authenticated link ([bleLinks]: deviceId ->
 * link session) and is offered notifications ([offered]: the local grant and its capability). Any other
 * Mac - also another trusted one - never gets notifications over BLE.
 */
internal fun notificationLinkCandidate(
    preferredDeviceId: String?,
    bleLinks: Map<String, String>,
    sessions: Set<String>,
    offered: (String) -> Boolean,
): Pair<String, String>? = preferredDeviceId
    ?.takeIf { it !in sessions && it in bleLinks && offered(it) }
    ?.let { it to bleLinks.getValue(it) }

/**
 * Macs that were notification targets-to-be over TCP (eligible: capability negotiated + granted) in
 * this run. A Mac's capabilities exist only while its session does, so without a session this is the
 * evidence that it takes notifications; a session that shows it no longer does (feature off there)
 * drops it, as does Forget. The local grant is still checked live by the caller.
 */
internal class RememberedNotificationMacs {
    private val macs = mutableSetOf<String>()

    /** [overTcp]: eligible Macs with a session now; [sessions]: every Mac with a session now. */
    @Synchronized
    fun update(overTcp: Set<String>, sessions: Set<String>) {
        macs += overTcp
        macs -= (sessions - overTcp)
    }

    @Synchronized
    operator fun contains(deviceId: String): Boolean = deviceId in macs

    @Synchronized
    fun forget(deviceId: String) {
        macs -= deviceId
    }
}

/**
 * One stable token per BLE link session, for [NotificationTargetTracker] (it compares tokens by
 * identity): the same link is one target session (reconciled once), a new link is a new one.
 */
internal class NotificationLinkTokens {
    private val tokens = mutableMapOf<String, Pair<String, Any>>()

    @Synchronized
    fun token(deviceId: String, linkSession: String): Any {
        tokens[deviceId]?.takeIf { it.first == linkSession }?.let { return it.second }
        val token = Any()
        tokens[deviceId] = linkSession to token
        return token
    }

    @Synchronized
    fun forget(deviceId: String) {
        tokens.remove(deviceId)
    }
}
