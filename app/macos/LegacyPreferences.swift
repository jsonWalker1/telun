import Foundation

/// One-time move of what the first builds stored in the "BridgeyMac" defaults suite to the standard defaults.
enum LegacyPreferences {
    private static let doneKey = "legacyPreferencesMigrated"

    static func migrateIfNeeded() {
        let current = UserDefaults.standard
        guard !current.bool(forKey: doneKey), let legacy = UserDefaults(suiteName: "BridgeyMac") else { return }
        if let deviceID = legacy.string(forKey: "deviceID"), UUID(uuidString: deviceID) != nil {
            current.set(deviceID, forKey: "deviceID")
        }
        if !(legacy.stringArray(forKey: "trustedDeviceIDs") ?? []).isEmpty {
            _ = MacTrustRegistry(migrating: [legacy])
        }
        current.set(true, forKey: doneKey)
    }
}
