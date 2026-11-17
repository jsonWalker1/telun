import Foundation

// BLE CONTROL PLANE (macOS side, decisions only). Mirrors android/.../BleControlPlane.kt. Small control
// and state messages of existing features go through PeerDelivery: the phone's TCP session when usable,
// else its authenticated BLE link (docs/protocol.md "BLE control plane"). No handshake, crypto, pairing or
// trust change; large data (files, screen, audio) stays TCP-only.

/// The capabilities each phone negotiated in its last TCP session. A session's capabilities disappear
/// with it; over the BLE link alone this is the evidence of what the phone takes. Removed by Forget.
struct LinkCapabilities {
    private var byDevice: [String: [String: Bool]] = [:]

    mutating func record(_ deviceID: String, _ capabilities: [String: Bool]) { byDevice[deviceID] = capabilities }
    func has(_ deviceID: String, _ featureKey: String) -> Bool { byDevice[deviceID]?[featureKey] == true }
    func of(_ deviceID: String) -> [String: Bool]? { byDevice[deviceID] }
    mutating func forget(_ deviceID: String) { byDevice[deviceID] = nil }
}

/// Whether a feature may use a phone's BLE link alone: no session (a session always decides), an
/// authenticated link, the phone took the feature in its last session, and this Mac still grants it.
func linkOffered(sessionUp: Bool, linkReady: Bool, peerTookFeature: Bool, locallyAllowed: Bool) -> Bool {
    !sessionUp && linkReady && peerTookFeature && locallyAllowed
}

/// The notice shown when a feature that needs the TCP session is used while only the BLE link is up.
func wifiRequiredNotice(peerName: String) -> String {
    "This needs Wi-Fi. Connect \(peerName) to the same Wi-Fi network as this Mac."
}

/// Clipboard kinds over BLE; over TCP they correlate by the envelope messageId, which BLE lacks.
let bleClipboardKinds: Set<String> = ["clipboard.update", "clipboard.rich", "clipboard.ack", "clipboard.rejected"]

/// The BLE form of a clipboard message: `{"messageId", "body"}` (body: the TCP plaintext as UTF-8; empty
/// for ack/rejected). Nil when it does not fit one BLE message (no fragmentation).
func bleClipboardPlaintext(messageID: String, plaintext: Data, budget: Int = BleWire.maxMessagePlaintext) -> Data? {
    guard !messageID.isEmpty, messageID.count <= 64, let body = String(data: plaintext, encoding: .utf8),
          let data = try? JSONSerialization.data(withJSONObject: ["messageId": messageID, "body": body]),
          data.count <= budget else { return nil }
    return data
}

/// (messageId, body) of a received BLE clipboard message, or nil when invalid.
func parseBleClipboard(_ plaintext: Data) -> (messageID: String, body: Data)? {
    guard let json = (try? JSONSerialization.jsonObject(with: plaintext)) as? [String: Any],
          let messageID = json["messageId"] as? String, !messageID.isEmpty, messageID.count <= 64 else { return nil }
    return (messageID, Data(((json["body"] as? String) ?? "").utf8))
}

/// Message ids already applied per sender over BLE (bounded): a clipboard retry is acknowledged again,
/// never applied twice - the BLE counterpart of the session's message-id cache.
struct RecentLinkMessageIDs {
    private var ids: [String: [String]] = [:]
    let limit: Int

    init(limit: Int = 64) { self.limit = limit }

    /// True when `messageID` is new for `sender` (and records it).
    mutating func accept(_ sender: String, _ messageID: String) -> Bool {
        var seen = ids[sender] ?? []
        guard !seen.contains(messageID) else { return false }
        seen.append(messageID)
        if seen.count > limit { seen.removeFirst(seen.count - limit) }
        ids[sender] = seen
        return true
    }

    mutating func forget(_ sender: String) { ids[sender] = nil }
}
