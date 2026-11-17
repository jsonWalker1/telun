package dev.bridgey.android

import org.json.JSONObject

// BLE CONTROL PLANE (Android side, decisions only). Small control/state messages of existing features
// go through PeerDelivery: the peer's TCP session when connected, else its authenticated BLE link
// (docs/protocol.md "BLE control plane"). Nothing here changes the handshake, crypto, pairing or trust:
// a link exists only to an already trusted device. Large data (files, screen, audio) stays TCP-only.

/**
 * The capabilities each peer negotiated in its last TCP session (`features.update`). A session's own
 * capabilities disappear with it; over the BLE link alone this is the evidence of what the peer takes.
 * Overwritten by every new session's features.update, removed by Forget.
 */
internal class LinkCapabilities {
    private val byDevice = mutableMapOf<String, Map<String, Boolean>>()

    @Synchronized
    fun record(deviceId: String, capabilities: Map<String, Boolean>) {
        byDevice[deviceId] = capabilities
    }

    @Synchronized
    fun has(deviceId: String, featureKey: String): Boolean = byDevice[deviceId]?.get(featureKey) == true

    @Synchronized
    fun of(deviceId: String): Map<String, Boolean>? = byDevice[deviceId]

    @Synchronized
    fun forget(deviceId: String) {
        byDevice.remove(deviceId)
    }
}

/**
 * Whether a feature may use [deviceId]'s BLE link alone: no session to it (a session always decides),
 * an authenticated link, the peer took the feature in its last session, and this side still grants it.
 */
internal fun linkOffered(sessionUp: Boolean, linkReady: Boolean, peerTookFeature: Boolean, locallyAllowed: Boolean): Boolean =
    !sessionUp && linkReady && peerTookFeature && locallyAllowed

/** The target-picker features that also work over a device's BLE link alone (UI and targets). */
internal val LINK_FEATURES = mapOf(
    FeatureApplicability.Feature.CLIPBOARD to BridgeyFeature.CLIPBOARD,
    FeatureApplicability.Feature.FIND_DEVICE to BridgeyFeature.FIND_DEVICE,
)

/** The notice shown when a feature that needs the TCP session is used while only the BLE link is up. */
internal fun wifiRequiredNotice(peerName: String) =
    "This needs Wi-Fi. Connect this phone to the same Wi-Fi network as $peerName."

/** Clipboard kinds carried over BLE; their TCP correlation is the envelope messageId, which BLE lacks. */
internal val BLE_CLIPBOARD_KINDS = setOf("clipboard.update", "clipboard.rich", "clipboard.ack", "clipboard.rejected")

/**
 * The BLE form of a clipboard message: `{"messageId", "body"}` (body: the TCP plaintext as UTF-8 - the
 * text, or the rich JSON; empty for ack/rejected). Null when it does not fit [budget]: the clipboard's
 * own 32 KiB limit stays, but over BLE only what fits one message goes (no fragmentation).
 */
internal fun bleClipboardPlaintext(messageId: String, plaintext: ByteArray, budget: Int = BleWire.MAX_MESSAGE_PLAINTEXT): ByteArray? {
    if (messageId.isEmpty() || messageId.length > 64) return null
    return JSONObject().put("messageId", messageId).put("body", String(plaintext, Charsets.UTF_8))
        .toString().toByteArray(Charsets.UTF_8).takeIf { it.size <= budget }
}

/** (messageId, body) of a received BLE clipboard message, or null when invalid. */
internal fun parseBleClipboard(plaintext: ByteArray): Pair<String, ByteArray>? = runCatching {
    val json = JSONObject(String(plaintext, Charsets.UTF_8))
    val messageId = json.getString("messageId").takeIf { it.isNotEmpty() && it.length <= 64 } ?: return null
    messageId to json.optString("body").toByteArray(Charsets.UTF_8)
}.getOrNull()

/**
 * Message ids already applied per sender over BLE (bounded): a retry of the same clipboard message is
 * acknowledged again, never applied twice - the BLE counterpart of the session's message-id cache.
 */
internal class RecentLinkMessageIds(private val limit: Int = 64) {
    private val ids = mutableMapOf<String, LinkedHashSet<String>>()

    /** True when [messageId] is new for [sender] (and records it). */
    @Synchronized
    fun accept(sender: String, messageId: String): Boolean {
        val seen = ids.getOrPut(sender) { LinkedHashSet() }
        if (!seen.add(messageId)) return false
        while (seen.size > limit) seen.remove(seen.first())
        return true
    }

    @Synchronized
    fun forget(sender: String) {
        ids.remove(sender)
    }
}
