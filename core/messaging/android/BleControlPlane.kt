package dev.telun.android

import org.json.JSONObject

// BLE CONTROL PLANE (Android side, decisions only). Small control/state messages of existing features
// go through PeerDelivery: the peer's TCP session when connected, else its authenticated BLE link
// (docs/protocol.md "BLE control plane"). Nothing here changes the handshake, crypto, pairing or trust:
// a link exists only to an already trusted device. Large data (files, screen, audio) stays TCP-only.

/** Where [LinkCapabilities] keeps its records across restarts: deviceId -> encoded record. */
internal interface LinkCapabilityStorage {
    fun loadLinkCapabilities(): Map<String, String>
    fun saveLinkCapabilities(deviceId: String, encoded: String)
    fun removeLinkCapabilities(deviceId: String)
}

/**
 * The capabilities each peer declared last: its TCP session's `features.update`, or (PROD-36) its
 * `features.link` over the current authenticated link while there is no session. A session's own
 * capabilities disappear with it; over the BLE link alone this is the evidence of what the peer takes.
 * Overwritten by every new session's features.update, removed by Forget. Persisted (D1, HW 2026-11-17),
 * so a BLE-only link right after an app restart still knows them. Only these peer-declared booleans are
 * kept: every use still needs an authenticated link and the local grant. At load, a record of a device
 * that is no longer trusted, or one that does not decode, is dropped (unknown = not offered).
 */
internal class LinkCapabilities(
    private val storage: LinkCapabilityStorage? = null,
    trustedDeviceIds: Set<String> = emptySet(),
) {
    private val byDevice = mutableMapOf<String, Map<String, Boolean>>()

    init {
        storage?.loadLinkCapabilities()?.forEach { (deviceId, encoded) ->
            val capabilities = decodeLinkCapabilities(encoded)
            if (deviceId in trustedDeviceIds && capabilities != null) byDevice[deviceId] = capabilities
            else storage.removeLinkCapabilities(deviceId)
        }
    }

    @Synchronized
    fun record(deviceId: String, capabilities: Map<String, Boolean>) {
        if (byDevice[deviceId] == capabilities) return
        byDevice[deviceId] = capabilities
        storage?.saveLinkCapabilities(deviceId, encodeLinkCapabilities(capabilities))
    }

    /**
     * [record] only while [stillCurrent] holds, checked under the same lock as [forget]: a late
     * features.update of a session ended by a QR replacement cannot outlive the replacement's reset
     * (security review L1, 2026-11-17).
     */
    @Synchronized
    fun recordIf(deviceId: String, capabilities: Map<String, Boolean>, stillCurrent: () -> Boolean) {
        if (stillCurrent()) record(deviceId, capabilities)
    }

    @Synchronized
    fun has(deviceId: String, featureKey: String): Boolean = byDevice[deviceId]?.get(featureKey) == true

    @Synchronized
    fun of(deviceId: String): Map<String, Boolean>? = byDevice[deviceId]

    @Synchronized
    fun forget(deviceId: String) {
        byDevice.remove(deviceId)
        storage?.removeLinkCapabilities(deviceId)
    }
}

internal fun encodeLinkCapabilities(capabilities: Map<String, Boolean>): String =
    JSONObject().put("v", 1).put("features", JSONObject(capabilities)).toString()

/** Null unless a version-1 record whose features are all booleans. */
internal fun decodeLinkCapabilities(encoded: String): Map<String, Boolean>? {
    val json = runCatching { JSONObject(encoded) }.getOrNull() ?: return null
    if (json.optInt("v") != 1) return null
    val features = json.optJSONObject("features") ?: return null
    return features.keys().asSequence().associateWith { key -> features.opt(key) as? Boolean ?: return null }
}

/**
 * Whether a feature may use [deviceId]'s BLE link alone: no session to it (a session always decides),
 * an authenticated link, the peer took the feature in its last session, and this side still grants it.
 */
internal fun linkOffered(sessionUp: Boolean, linkReady: Boolean, peerTookFeature: Boolean, locallyAllowed: Boolean): Boolean =
    !sessionUp && linkReady && peerTookFeature && locallyAllowed

/** The target-picker features that also work over a device's BLE link alone (UI and targets). */
internal val LINK_FEATURES = mapOf(
    FeatureApplicability.Feature.CLIPBOARD to TelunFeature.CLIPBOARD,
    FeatureApplicability.Feature.FIND_DEVICE to TelunFeature.FIND_DEVICE,
)

/**
 * The device card's note while only the BLE link is up. Until the Mac's capabilities are known (no
 * session with it since this install) nothing goes over the link, so the note promises nothing.
 */
internal fun bluetoothOnlyNote(peerName: String, capabilitiesKnown: Boolean): String =
    if (capabilitiesKnown) {
        "Connected over Bluetooth. Notifications, calls, clipboard, battery and Ring work; files and media need Wi‑Fi."
    } else {
        "Connected over Bluetooth. Connect this phone to the same Wi-Fi network as $peerName once to turn on notifications, calls, clipboard, battery and Ring over Bluetooth."
    }

/**
 * PROD-36: a `features.link` payload (as features.update: version 1, every feature a boolean; a feature
 * a legacy peer may omit counts as off). Null = invalid, nothing recorded.
 */
internal fun parseLinkFeatureState(plaintext: ByteArray, enabledByLegacyPeer: (TelunFeature) -> Boolean): Map<String, Boolean>? {
    val payload = runCatching { JSONObject(plaintext.toString(Charsets.UTF_8)) }.getOrNull() ?: return null
    if (payload.optInt("version") != 1) return null
    val values = payload.optJSONObject("features") ?: return null
    return TelunFeature.entries.associate { feature ->
        val value = values.opt(feature.key)
        feature.key to when {
            value is Boolean -> value
            value == null && !enabledByLegacyPeer(feature) -> false
            else -> return null
        }
    } + (ClipboardSensitivity.MAC_CAPABILITY to (values.opt(ClipboardSensitivity.MAC_CAPABILITY) == true))
}

/** The notice shown when a feature that needs the TCP session is used while only the BLE link is up. */
internal fun wifiRequiredNotice(peerName: String) =
    // TLN-0018: the usual cause is a Wi-Fi link that is reconnecting, not a phone off the network.
    "This needs Wi-Fi. $peerName is connected over Bluetooth only right now; ${ProductName.DISPLAY} reconnects over Wi-Fi by itself. Try again in a moment, or check that this phone is on the same Wi-Fi as $peerName."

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
