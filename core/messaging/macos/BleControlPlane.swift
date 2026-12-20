import Foundation

// BLE CONTROL PLANE (macOS side, decisions only). Mirrors android/.../BleControlPlane.kt. Small control
// and state messages of existing features go through PeerDelivery: the phone's TCP session when usable,
// else its authenticated BLE link (docs/protocol.md "BLE control plane"). No handshake, crypto, pairing or
// trust change; large data (files, screen, audio) stays TCP-only.

/// The capabilities each phone declared last: in its TCP session's features.update, or (PROD-36) its
/// `features.link` over the current authenticated link while there is no session. A session's own
/// capabilities disappear with it; over the BLE link alone this is the evidence of what the phone
/// takes. Removed by Forget.
/// Persisted in the settings defaults (D1, HW 2026-11-17), so a BLE-only link right after an app restart
/// still knows them. Only these phone-declared booleans are kept: every use still needs an authenticated
/// link and the local grant. At load, a record of a device that is no longer trusted, or one that does
/// not decode, is dropped (unknown = not offered).
struct LinkCapabilities {
    static let keyPrefix = "settings.link."
    static let keySuffix = ".capabilities"

    private var byDevice: [String: [String: Bool]] = [:]
    private let defaults: UserDefaults?

    /// `trustedDeviceIDs == nil` means the trust state is UNKNOWN (unreadable): nothing is loaded and nothing is
    /// deleted. An empty set is a known "no trusted device" and prunes every record (N4, F1).
    init(defaults: UserDefaults? = nil, trustedDeviceIDs: Set<String>? = []) {
        self.defaults = defaults
        guard let defaults, let trustedDeviceIDs else { return }
        for (key, value) in defaults.dictionaryRepresentation()
        where key.hasPrefix(Self.keyPrefix) && key.hasSuffix(Self.keySuffix) {
            let deviceID = String(key.dropFirst(Self.keyPrefix.count).dropLast(Self.keySuffix.count))
            if trustedDeviceIDs.contains(deviceID), let encoded = value as? String,
               let capabilities = decodeLinkCapabilities(encoded) {
                byDevice[deviceID] = capabilities
            } else {
                defaults.removeObject(forKey: key)
            }
        }
    }

    mutating func record(_ deviceID: String, _ capabilities: [String: Bool]) {
        guard byDevice[deviceID] != capabilities else { return }
        byDevice[deviceID] = capabilities
        defaults?.set(encodeLinkCapabilities(capabilities), forKey: Self.key(deviceID))
    }
    func has(_ deviceID: String, _ featureKey: String) -> Bool { byDevice[deviceID]?[featureKey] == true }
    func of(_ deviceID: String) -> [String: Bool]? { byDevice[deviceID] }
    mutating func forget(_ deviceID: String) {
        byDevice[deviceID] = nil
        defaults?.removeObject(forKey: Self.key(deviceID))
    }

    private static func key(_ deviceID: String) -> String { keyPrefix + deviceID + keySuffix }
}

func encodeLinkCapabilities(_ capabilities: [String: Bool]) -> String {
    let data = try? JSONSerialization.data(withJSONObject: ["v": 1, "features": capabilities], options: [.sortedKeys])
    return data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
}

/// Nil unless a version-1 record whose features are all booleans.
func decodeLinkCapabilities(_ encoded: String) -> [String: Bool]? {
    guard let json = (try? JSONSerialization.jsonObject(with: Data(encoded.utf8))) as? [String: Any],
          let version = json["v"] as? Int, version == 1,
          let features = json["features"] as? [String: Any] else { return nil }
    var capabilities: [String: Bool] = [:]
    for (key, value) in features {
        // JSONSerialization reads true/false as NSNumber; only a real boolean counts.
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        capabilities[key] = number.boolValue
    }
    return capabilities
}

/// The phone card's note while only the BLE link is up. Until the phone's capabilities are known (no
/// session with it since this install) nothing goes over the link, so the note promises nothing.
func bluetoothOnlyNote(capabilitiesKnown: Bool) -> String {
    capabilitiesKnown
        ? "Connected over Bluetooth. Notifications, calls, clipboard, battery and Ring work; connect the phone to the same Wi-Fi network for everything else."
        : "Connected over Bluetooth. Connect the phone to the same Wi-Fi network once to turn on notifications, calls, clipboard, battery and Ring over Bluetooth."
}

/// Whether a feature may use a phone's BLE link alone: no session (a session always decides), an
/// authenticated link, the phone took the feature in its last session, and this Mac still grants it.
func linkOffered(sessionUp: Bool, linkReady: Bool, peerTookFeature: Bool, locallyAllowed: Bool) -> Bool {
    !sessionUp && linkReady && peerTookFeature && locallyAllowed
}

/// PROD-36: a `features.link` payload (as features.update: version 1, every feature a boolean; a feature
/// a legacy peer may omit counts as off). Nil = invalid, nothing recorded.
func linkFeatureCapabilities(_ plaintext: Data) -> [String: Bool]? {
    guard let object = try? JSONSerialization.jsonObject(with: plaintext) as? [String: Any],
          object["version"] as? Int == 1, let features = object["features"] as? [String: Any] else { return nil }
    var capabilities: [String: Bool] = [:]
    for feature in BridgeyFeature.allCases {
        switch features[feature.rawValue] {
        case let value as NSNumber where CFGetTypeID(value) == CFBooleanGetTypeID(): capabilities[feature.rawValue] = value.boolValue
        case nil where !featureEnabledByLegacyPeer(feature): capabilities[feature.rawValue] = false
        default: return nil
        }
    }
    return capabilities
}

/// The notice shown when a feature that needs the TCP session is used while only the BLE link is up.
func wifiRequiredNotice(peerName: String) -> String {
    // TLN-0018: the usual cause is a Wi-Fi link that is reconnecting, not a phone off the network.
    "This needs Wi-Fi. \(peerName) is connected over Bluetooth only right now; \(ProductName.display) reconnects over Wi-Fi by itself. Try again in a moment, or check that \(peerName) is on the same Wi-Fi as this Mac."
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
