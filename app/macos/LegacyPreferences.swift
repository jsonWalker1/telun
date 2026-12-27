import Foundation

/// One-time move of what the first builds stored in the "TelunMac" defaults suite to the standard defaults.
enum LegacyPreferences {
    private static let doneKey = "legacyPreferencesMigrated"

    static func migrateIfNeeded() {
        let current = UserDefaults.standard
        guard !current.bool(forKey: doneKey), let legacy = UserDefaults(suiteName: "TelunMac") else { return }
        if let deviceID = legacy.string(forKey: "deviceID"), UUID(uuidString: deviceID) != nil {
            current.set(deviceID, forKey: "deviceID")
        }
        _ = MacTrustRegistry(migrating: [legacy]) // only deletes the old pin copies of that suite; pins are never imported (audit S-1)
        current.set(true, forKey: doneKey)
    }
}
