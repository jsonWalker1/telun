import Foundation
import Security

struct MacTrustedDevice: Codable, Equatable {
    let id: String
    var name: String
    let identityKey: String
    // Optional descriptive metadata (multi-device Core). Absent in records written by earlier
    // releases, which therefore decode unchanged. Never part of identity.
    var platform: String? = nil
    var deviceType: String? = nil
    var protocolVersion: Int? = nil
    var lastSeen: Date? = nil
    /// QR Pairing v1 E5: the platform the device authenticated in a verified QR M4 (item 0x45), written
    /// only together with a QR pin. Never written from discovery or a legacy reconnect; absent for
    /// six-digit pins. Only a pin with "android" here can be a repair target (docs/QR_PAIRING_V1.md R4a).
    var verifiedPlatform: String? = nil
}

/// What a QR pin write expects to find (compare-and-set, QR Pairing v1 §6.4 R3-2).
enum PinExpectation: Equatable {
    case absent
    case key(String)
}

/// The result of a QR pin write (§6.4): `refreshed` = the same key (no reset), `replaced` = another
/// key (the caller resets the device's state in the same step), `failed` = nothing written.
enum PinWriteResult: Equatable {
    case created(deviceID: String)
    case refreshed(deviceID: String)
    case replaced(deviceID: String)
    case failed
}

final class MacTrustRegistry {
    private let service: String
    private let account: String
    private var devicesByID: [String: MacTrustedDevice]

    /// Test seam: replaces the Keychain write (true = stored).
    private let persist: ((Data) -> Bool)?

    init(
        service: String = "dev.bridgey.mac.trust",
        account: String = "trusted-devices-v1",
        migrating defaultsStores: [UserDefaults] = [.standard],
        persist: ((Data) -> Bool)? = nil
    ) {
        self.service = service
        self.account = account
        self.persist = persist
        devicesByID = Self.loadFromKeychain(service: service, account: account)
        defaultsStores.forEach(migrateDefaults)
    }

    var deviceIDs: Set<String> { Set(devicesByID.keys) }

    var devices: [MacTrustedDevice] { Array(devicesByID.values) }

    func identityKey(for deviceID: String) -> String? {
        devicesByID[deviceID]?.identityKey
    }

    func device(_ deviceID: String) -> MacTrustedDevice? { devicesByID[deviceID] }

    /// QR path only (§4.3, E3): the record whose deviceId has the same UUID value, whatever its spelling.
    func device(matchingUUIDOf deviceID: String) -> MacTrustedDevice? {
        guard let uuid = UUID(uuidString: deviceID) else { return nil }
        return devicesByID.values.first { UUID(uuidString: $0.id) == uuid }
    }

    /// The only writer of QR pins (§6.4): compare-and-set against `expected`, looked up by UUID value,
    /// written under the stored spelling if one exists. The in-memory state is rolled back when the
    /// Keychain write fails. A replacement keeps the stored name (D10).
    func replacePin(deviceID: String, expected: PinExpectation, identityKey: String, name: String,
                    verifiedPlatform: String, at date: Date) -> PinWriteResult {
        guard UUID(uuidString: deviceID) != nil, Data(base64Encoded: identityKey) != nil else { return .failed }
        let existing = device(matchingUUIDOf: deviceID)
        switch (expected, existing) {
        case (.absent, nil): break
        case let (.key(key), record?) where record.identityKey == key: break
        default: return .failed
        }
        let storedID = existing?.id ?? deviceID
        let result: PinWriteResult
        var record: MacTrustedDevice
        if var current = existing {
            result = current.identityKey == identityKey ? .refreshed(deviceID: storedID) : .replaced(deviceID: storedID)
            if current.identityKey != identityKey {
                current = MacTrustedDevice(id: storedID, name: current.name, identityKey: identityKey)
            }
            record = current
        } else {
            guard !name.isEmpty else { return .failed }
            result = .created(deviceID: storedID)
            record = MacTrustedDevice(id: storedID, name: name, identityKey: identityKey)
        }
        record.verifiedPlatform = verifiedPlatform
        record.lastSeen = date
        let previous = devicesByID[storedID]
        devicesByID[storedID] = record
        guard save() else {
            devicesByID[storedID] = previous
            return .failed
        }
        return result
    }

    @discardableResult
    func remember(deviceID: String, name: String, identityKey: String) -> Bool {
        guard UUID(uuidString: deviceID) != nil,
              !name.isEmpty,
              Data(base64Encoded: identityKey) != nil else { return false }
        let previous = devicesByID[deviceID]
        if var existing = previous, existing.identityKey == identityKey {
            existing.name = name
            devicesByID[deviceID] = existing
        } else {
            devicesByID[deviceID] = MacTrustedDevice(id: deviceID, name: name, identityKey: identityKey)
        }
        guard save() else {
            devicesByID[deviceID] = previous
            return false
        }
        return true
    }

    /// Updates descriptive metadata of an existing record; the identity key is never touched.
    @discardableResult
    func updateMetadata(deviceID: String, name: String, platform: String?, deviceType: String?,
                        protocolVersion: Int?, lastSeen: Date) -> Bool {
        guard let previous = devicesByID[deviceID] else { return false }
        var updated = previous
        if !name.isEmpty { updated.name = name }
        updated.platform = platform ?? previous.platform
        updated.deviceType = deviceType ?? previous.deviceType
        updated.protocolVersion = protocolVersion ?? previous.protocolVersion
        updated.lastSeen = lastSeen
        devicesByID[deviceID] = updated
        guard save() else {
            devicesByID[deviceID] = previous
            return false
        }
        return true
    }

    /// Removes the pin. True when the pin is gone from the Keychain too (or there was none); false when the
    /// Keychain write failed, in which case the record is restored and stays trusted (B-02): the caller
    /// must not report the device as forgotten.
    @discardableResult
    func remove(deviceID: String) -> Bool {
        guard let previous = devicesByID.removeValue(forKey: deviceID) else { return true }
        guard save() else {
            devicesByID[deviceID] = previous
            return false
        }
        return true
    }

    private func migrateDefaults(_ defaults: UserDefaults) {
        let ids = defaults.stringArray(forKey: "trustedDeviceIDs") ?? []
        var importedKeys: [String] = []
        var changed = false
        for id in ids where UUID(uuidString: id) != nil {
            let identityKeyName = "trusted.\(id).identityKey"
            let nameKey = "trusted.\(id).name"
            guard let identityKey = defaults.string(forKey: identityKeyName),
                  Data(base64Encoded: identityKey) != nil else { continue }
            let name = defaults.string(forKey: nameKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
            devicesByID[id] = MacTrustedDevice(
                id: id,
                name: name?.isEmpty == false ? name! : "Unknown device",
                identityKey: identityKey
            )
            importedKeys.append(contentsOf: [identityKeyName, nameKey])
            changed = true
        }
        guard changed, save() else { return }
        importedKeys.forEach(defaults.removeObject(forKey:))
        defaults.removeObject(forKey: "trustedDeviceIDs")
    }

    private static func loadFromKeychain(service: String, account: String) -> [String: MacTrustedDevice] {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let decoded = try? JSONDecoder().decode([String: MacTrustedDevice].self, from: data) else {
            return [:]
        }
        return decoded.filter { id, device in
            id == device.id && UUID(uuidString: id) != nil && Data(base64Encoded: device.identityKey) != nil
        }
    }

    private func save() -> Bool {
        guard let data = try? JSONEncoder().encode(devicesByID) else { return false }
        if let persist { return persist(data) }
        let status = SecItemUpdate(
            baseQuery as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var item = baseQuery
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        item[kSecValueData as String] = data
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    func deleteStorageForTesting() {
        SecItemDelete(baseQuery as CFDictionary)
        devicesByID.removeAll()
    }

    private var baseQuery: [String: Any] {
        Self.baseQuery(service: service, account: account)
    }

    private static func baseQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
