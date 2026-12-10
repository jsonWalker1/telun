import Foundation

// REMOTE NOTIFICATION DOMAIN, persistence (spec §6): DismissIntents survive a Mac restart. One
// UserDefaults key per phone, like LinkCapabilities. Only identity, revision, delivery and creation
// time - never content or action tokens. Records of a phone that is no longer trusted, and unreadable
// ones, are dropped at load. TTL and the per-phone limit are applied by NotificationDomain.

struct DismissIntentStore {
    static let keyPrefix = "settings.notifications."
    static let keySuffix = ".dismissIntents"

    private let defaults: UserDefaults?

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
    }

    /// `trustedDeviceIDs == nil` means the trust state is UNKNOWN (unreadable): nothing is returned and nothing is
    /// deleted. An empty set is a known "no trusted device" and prunes every record (N4, F1).
    func load(trustedDeviceIDs: Set<String>?) -> [DismissIntent] {
        guard let defaults, let trustedDeviceIDs else { return [] }
        var loaded: [DismissIntent] = []
        for (key, value) in defaults.dictionaryRepresentation()
        where key.hasPrefix(Self.keyPrefix) && key.hasSuffix(Self.keySuffix) {
            let deviceID = String(key.dropFirst(Self.keyPrefix.count).dropLast(Self.keySuffix.count))
            if trustedDeviceIDs.contains(deviceID), let encoded = value as? String,
               let intents = decodeDismissIntents(encoded, deviceID: deviceID) {
                loaded += intents
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        return loaded
    }

    /// Replaces [deviceID]'s record; an empty list removes it.
    func save(_ intents: [DismissIntent], for deviceID: String) {
        guard let defaults else { return }
        let own = intents.filter { $0.identity.deviceID == deviceID }
        if own.isEmpty {
            defaults.removeObject(forKey: Self.key(deviceID))
        } else {
            defaults.set(encodeDismissIntents(own), forKey: Self.key(deviceID))
        }
    }

    private static func key(_ deviceID: String) -> String { keyPrefix + deviceID + keySuffix }
}

private struct StoredDismissIntents: Codable {
    struct Item: Codable {
        let n: String
        let r: Int64?
        let d: DismissIntent.Delivery
        let c: Double
    }

    let v: Int
    let items: [Item]
}

func encodeDismissIntents(_ intents: [DismissIntent]) -> String {
    let stored = StoredDismissIntents(v: 1, items: intents.map {
        .init(n: $0.identity.notificationID, r: $0.revision, d: $0.delivery, c: $0.createdAt.timeIntervalSince1970)
    })
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return (try? encoder.encode(stored)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
}

/// Nil unless a version-1 record whose ids are all Android notification ids (64 lowercase hex).
func decodeDismissIntents(_ encoded: String, deviceID: String) -> [DismissIntent]? {
    guard let stored = try? JSONDecoder().decode(StoredDismissIntents.self, from: Data(encoded.utf8)),
          stored.v == 1,
          stored.items.allSatisfy({ isValidAndroidNotificationID($0.n) }) else { return nil }
    return stored.items.map {
        DismissIntent(identity: NotificationIdentity(deviceID: deviceID, notificationID: $0.n), revision: $0.r,
                      delivery: $0.d, createdAt: Date(timeIntervalSince1970: $0.c))
    }
}
