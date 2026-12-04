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

/// What a Forget actually did (N4, F3). The three outcomes are different facts for the user.
enum ForgetOutcome: Equatable {
    /// Removed and verified; the revocation entry is cleared.
    case completed
    /// The revocation is recorded and the device is untrusted from now on, but a store could not be finished;
    /// the next launch retries.
    case incomplete
    /// The revocation could not be recorded. NOTHING changed: the device is still trusted and may reconnect.
    case notStarted

    /// The user-facing text for the device named, or nil when nothing needs saying. It never claims more than
    /// happened: `.notStarted` says the device was NOT removed and may be unknown if the Keychain is unreadable;
    /// `.incomplete` says it is blocked but its removal is not finished.
    func message(deviceName: String?, productName: String) -> String? {
        let subject = deviceName.map { "“\($0)”" } ?? "A device"
        switch self {
        case .completed:
            return nil
        case .incomplete:
            return "\(subject) is blocked and can't connect, but its removal isn't finished. Restart \(productName) to finish removing it; until then it stays blocked."
        case .notStarted:
            return "\(subject) was not removed. Nothing was changed, so it is still paired. If the Keychain can't be read, its connection status isn't known. Try again once it is readable."
        }
    }

    /// Only a Forget that really took effect resets the device's other state and ends its session.
    var tookEffect: Bool { self != .notStarted }
}

/// Why this registry cannot answer trust questions (N4). While it is set the registry exposes NO pin, accepts no
/// write and never touches the Keychain blob: an unreadable trust state is not an empty one.
enum TrustLock: Equatable {
    /// The trust blob could not be read or decoded.
    case trustUnreadable
    /// The revocation record could not be read, so which devices were forgotten is unknown.
    case revocationsUnreadable
}

final class MacTrustRegistry {
    private let service: String
    private let account: String
    private let legacyStores: [UserDefaults]
    private let revocations: RevocationStoring
    private let keychain: KeychainItemAccess
    private var devicesByID: [String: MacTrustedDevice] = [:]

    /// Non-nil while trust cannot be established; see [TrustLock]. Authentication fails closed meanwhile.
    private(set) var lock: TrustLock?

    /// Test seam: replaces the Keychain write (true = stored).
    private let persist: ((Data) -> Bool)?

    init(
        service: String = "dev.bridgey.mac.trust",
        account: String = "trusted-devices-v1",
        migrating defaultsStores: [UserDefaults] = [.standard],
        persist: ((Data) -> Bool)? = nil,
        revocations: RevocationStoring? = nil,
        keychain: KeychainItemAccess = SystemKeychainItem()
    ) {
        self.service = service
        self.account = account
        self.persist = persist
        self.legacyStores = defaultsStores
        self.keychain = keychain
        self.revocations = revocations ?? KeychainRevocationStore(service: service + ".revoked", keychain: keychain)
        load()
    }

    /// True while the registry cannot establish trust (see [lock]).
    var isLocked: Bool { lock != nil }

    /// Reads the trust blob and the revocation record again, e.g. after the Keychain became readable. Returns
    /// true when trust is established. Safe to call at any time: nothing is written until both reads succeeded.
    @discardableResult
    func retryLoad() -> Bool {
        load()
        return lock == nil
    }

    /// The only place that fills `devicesByID`. A failed read never becomes an empty registry: it sets [lock],
    /// leaves the registry empty and writes nothing, so the Keychain blob (which may still hold every pin) is
    /// never overwritten with what could not be read.
    private func load() {
        lock = nil
        devicesByID = [:]
        switch keychain.read(service: service, account: account) {
        case .notFound:
            break // a successfully read, empty registry
        case .failure:
            lock = .trustUnreadable
            return
        case let .found(data):
            guard let decoded = try? JSONDecoder().decode([String: MacTrustedDevice].self, from: data) else {
                lock = .trustUnreadable // present but not decodable: never treated as empty, never overwritten
                return
            }
            devicesByID = decoded.filter { id, device in
                id == device.id && UUID(uuidString: id) != nil && Data(base64Encoded: device.identityKey) != nil
            }
        }
        // F2: the revocation record is read ONCE per load. Every later step uses this snapshot, so a transient
        // failure of a second read can never turn a pending revocation into "nothing pending".
        let snapshot = revocations.read()
        if snapshot == .unreadable {
            devicesByID = [:] // which devices were forgotten is unknown: trust none of them, write nothing
            lock = .revocationsUnreadable
            return
        }
        let revoked = snapshot.pendingIDs
        finishPendingRemovals(revoked)
        legacyStores.forEach { migrateDefaults($0, revoked: revoked) }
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
        guard lock == nil, !isRevocationPending(deviceID) else { return .failed } // finish the Forget first (N4)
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
        guard lock == nil, !isRevocationPending(deviceID) else { return false } // finish the Forget first (N4)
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

    /// The Forgets that began and are still not verified complete (empty when the record is unreadable: then
    /// nothing is known and nothing is claimed). After a load this is what a restart could not finish.
    func pendingRevocations() -> Set<String> { revocations.read().pendingIDs }

    /// The revocation record with its three states; `unreadable` is never `empty`.
    func revocationState() -> RevocationState { revocations.read() }

    /// True while the device's Forget has begun and is not verified complete (N4).
    func isRevocationPending(_ deviceID: String) -> Bool {
        switch revocations.read() {
        case .unreadable: return true // unknown is treated as pending: no pin is created or refreshed meanwhile
        case .empty: return false
        case let .ids(ids): return ids.contains { Self.sameDevice($0, deviceID) }
        }
    }

    /// N4: Forget. The revocation is recorded first; then the record is removed from memory and the Keychain
    /// blob (one atomic `SecItemUpdate`, the pin and all its metadata are one record), the legacy
    /// `UserDefaults` copy that a later launch could re-import is removed, and only then is the record
    /// cleared. The record is removed from memory whatever happens, so this process never trusts the device
    /// again. Returns true only when the removal reached the Keychain and the revocation entry is cleared;
    /// false means it is incomplete (the entry stays, the device stays untrusted, the next launch retries)
    /// or, if the revocation could not be recorded at all, that nothing was changed. Never rolls back silently.
    @discardableResult
    func remove(deviceID: String) -> Bool { forget(deviceID: deviceID) == .completed }

    /// [remove] with the outcome spelled out, for the one caller that must tell the user the truth.
    func forget(deviceID: String) -> ForgetOutcome {
        guard revocations.begin(deviceID) else { return .notStarted } // nothing changed: the device stays trusted
        return finishRemoval(of: deviceID) ? .completed : .incomplete
    }

    private func finishRemoval(of deviceID: String) -> Bool {
        for id in devicesByID.keys where Self.sameDevice(id, deviceID) { devicesByID.removeValue(forKey: id) }
        removeLegacyCopies(of: deviceID)
        guard save() else { return false } // refused while locked: the blob is never rewritten from an unread state
        return revocations.complete(deviceID)
    }

    /// A Forget interrupted before it was verified complete is finished before anything connects. Only called
    /// with both the blob and the revocation record read successfully; `revoked` is that one snapshot.
    private func finishPendingRemovals(_ revoked: Set<String>) {
        for id in revoked { _ = finishRemoval(of: id) }
    }

    /// The pre-Keychain copies (`trusted.<id>.*`, `trustedDeviceIDs`) that `migrateDefaults` would import again.
    private func removeLegacyCopies(of deviceID: String) {
        for defaults in legacyStores {
            for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("trusted.") {
                let id = key.dropFirst("trusted.".count).prefix { $0 != "." }
                if Self.sameDevice(String(id), deviceID) { defaults.removeObject(forKey: key) }
            }
            if let ids = defaults.stringArray(forKey: "trustedDeviceIDs") {
                let kept = ids.filter { !Self.sameDevice($0, deviceID) }
                if kept.count != ids.count { defaults.set(kept, forKey: "trustedDeviceIDs") }
            }
        }
    }

    /// The same device, exact or by UUID value.
    static func sameDevice(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard let x = UUID(uuidString: a), let y = UUID(uuidString: b) else { return false }
        return x == y
    }

    private func migrateDefaults(_ defaults: UserDefaults, revoked: Set<String>) {
        let ids = defaults.stringArray(forKey: "trustedDeviceIDs") ?? []
        var importedKeys: [String] = []
        var changed = false
        guard lock == nil else { return } // never import into, or write over, a trust state that is unreadable
        for id in ids where UUID(uuidString: id) != nil && !revoked.contains(where: { Self.sameDevice($0, id) }) {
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

    private func save() -> Bool {
        guard lock == nil else { return false } // an unreadable trust state is never overwritten
        guard let data = try? JSONEncoder().encode(devicesByID) else { return false }
        if let persist { return persist(data) }
        return keychain.write(service: service, account: account, data: data)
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
