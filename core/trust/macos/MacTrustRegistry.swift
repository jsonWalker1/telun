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

    // TRUST GENERATION (C2.2, M2). A per-device counter that moves on EVERY change of what the device is trusted with: a pin created, a pin whose key differs, a Forget, a
    // replacement by QR, an import, a reload. It never moves for a refresh with the same key or for metadata. A TLS session captures the value when it is registered and is
    // valid only while it is unchanged, so A -> B -> A, or Forget and a new pairing with the same key, cannot make a stale session valid again, whatever hooks ran.
    private var trustClock: UInt64 = 1
    private var trustEpoch: UInt64 = 1
    private var trustChangedAt: [String: UInt64] = [:]

    /// A pin only ever holds a UUID device id and a base64 identity key; anything else is not a pin.
    private static func isStorable(id: String, identityKey: String) -> Bool {
        UUID(uuidString: id) != nil && Data(base64Encoded: identityKey) != nil
    }

    /// The pre-Keychain layout in UserDefaults: one id list, and `trusted.<id>.<field>` per device.
    private static let legacyIDList = "trustedDeviceIDs"
    private static func legacyField(_ id: String, _ field: String) -> String { "trusted.\(id).\(field)" }

    func trustGeneration(of deviceID: String) -> UInt64 { max(trustEpoch, trustChangedAt[deviceID.lowercased()] ?? 0) }

    private func noteTrustChange(_ deviceID: String) {
        trustClock += 1
        trustChangedAt[deviceID.lowercased()] = trustClock
    }

    /// Test seam: replaces the Keychain write (true = stored).
    private let persist: ((Data) -> Bool)?

    /// S-1: removes everything this Mac keeps PER DEVICE besides the pin (the grants). It runs BEFORE the revocation entry is cleared, in a Forget, in the finish of an interrupted
    /// Forget at launch, and in a recovery, so a crash after the pin is gone can no longer leave grants behind with no entry to finish them: the entry stays until they are gone.
    /// It cannot fail (`UserDefaults` has no failable write); the residual risk of a power loss before the preferences daemon flushes is documented on `BridgeySettings.removeDevice`.
    private let devicePurge: ((String) -> Void)?

    /// S-1: every device id that has per-device state (grants) stored, pinned or not. A recovery from a lost revocation record purges these too: the lost entries may have named a
    /// device whose pin is already gone and whose grants are not (a crash before this change), and a later pairing of that id would inherit them.
    private let devicesWithState: (() -> Set<String>)?

    init(
        service: String = "dev.bridgey.mac.trust",
        account: String = "trusted-devices-v1",
        migrating defaultsStores: [UserDefaults] = [.standard],
        persist: ((Data) -> Bool)? = nil,
        revocations: RevocationStoring? = nil,
        keychain: KeychainItemAccess = SystemKeychainItem(),
        devicePurge: ((String) -> Void)? = nil,
        devicesWithState: (() -> Set<String>)? = nil
    ) {
        self.service = service
        self.account = account
        self.persist = persist
        self.devicePurge = devicePurge
        self.devicesWithState = devicesWithState
        self.legacyStores = defaultsStores
        self.keychain = keychain
        self.revocations = revocations ?? KeychainRevocationStore(service: service + ".revoked", markerService: service, keychain: keychain)
        load()
    }

    /// True while the registry cannot establish trust (see [lock]).
    var isLocked: Bool { lock != nil }

    /// How a recovery ended (C2.8, F3). `removedIDs` are the devices whose pins were (or may have been) destroyed: the caller resets their other state and ends their sessions.
    enum Recovery: Equatable {
        /// The registry is not locked by a lost record, or the evidence is not a loss (a transient failure, or the record reads again): NOTHING was destroyed.
        case notRecovered
        /// A destructive step ran but a later one failed: no trusted pin is left, the registry stays locked (fail-closed) and the call can be repeated.
        case failed(removedIDs: Set<String>)
        case completed(removedIDs: Set<String>)
    }

    /// The explicit recovery from a LOST or corrupt revocation record. It is Forget of EVERY device and is never weaker than Forget:
    ///  0. a FRESH read of the record decides (not the cached lock): only evidence of a loss proceeds; a transient failure or a record that reads again destroys nothing;
    ///  1. the ids of every stored pin are collected (the blob and the legacy copies; the lost entries may have named any of them);
    ///  2. EVERY legacy UserDefaults copy is removed (otherwise the next load would import a forgotten pin again);
    ///  3. the trust blob is emptied (LINEARIZATION POINT of the trust: from here no pin exists);
    ///  4. the revocation record is re-initialized as empty (record first, marker second: a crash between them heals on the next read);
    ///  5. the registry reloads, which moves every trust generation (a TLS session captured before is invalid at its next use).
    /// A failure at any step leaves the registry locked and trusting nothing; a crash anywhere is the same, and repeating the call is safe (idempotent). The CALLER ends TLS and V1
    /// sessions and resets per-device state for `removedIDs`, after this returns and outside any lock. Never called automatically, and not wired to a UI (a product decision).
    @discardableResult
    func recoverLostRevocations() -> Recovery {
        guard lock == .revocationsUnreadable, let store = revocations as? KeychainRevocationStore else { return .notRecovered }
        switch store.evidence() {
        case .transient: return .notRecovered
        case .readable: _ = retryLoad(); return .notRecovered                   // it reads again: nothing is lost
        case .lost: break
        }
        // The ids must be known BEFORE anything is destroyed (their sessions and state are ended afterwards): a blob that cannot be read or decoded now stops the recovery.
        guard let pinned = storedIDsForRecovery() else { return .notRecovered }
        let ids = pinned.union(devicesWithState?() ?? [])                       // S-1: also the ids that only have grants left (no pin)
        guard removeAllLegacyCopies() else { return .failed(removedIDs: ids) }
        guard let empty = try? JSONEncoder().encode([String: MacTrustedDevice]()), keychain.write(service: service, account: account, data: empty) else { return .failed(removedIDs: ids) }
        for id in ids { noteTrustChange(id); devicePurge?(id) }                  // S-1: the grants go with the pins, before the record is known again
        guard store.recoverAfterLoss() else { return .failed(removedIDs: ids) }
        guard retryLoad() else { return .failed(removedIDs: ids) }
        return .completed(removedIDs: ids)
    }

    /// The ids that have `settings.device.<id>.<feature>` grants in `defaults`, whatever the feature (one this version no longer knows included).
    static func deviceIDsWithGrants(in defaults: UserDefaults) -> Set<String> {
        let prefix = "settings.device."
        var ids = Set<String>()
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            let id = String(key.dropFirst(prefix.count).prefix { $0 != "." })
            if !id.isEmpty { ids.insert(id) }
        }
        return ids
    }

    /// Every device id this registry may hold a pin for, from the blob (decoded loosely: only the keys) and from every legacy store.
    private func storedIDsForRecovery() -> Set<String>? {
        var ids = Set<String>()
        switch keychain.read(service: service, account: account) {
        case .failure: return nil
        case .notFound: break
        case let .found(data):
            guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            ids.formUnion(raw.keys.filter { UUID(uuidString: $0) != nil })
        }
        for defaults in legacyStores {
            ids.formUnion((defaults.stringArray(forKey: Self.legacyIDList) ?? []).filter { UUID(uuidString: $0) != nil })
            for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("trusted.") {
                let id = String(key.dropFirst("trusted.".count).prefix { $0 != "." })
                if UUID(uuidString: id) != nil { ids.insert(id) }
            }
        }
        return ids
    }

    /// Removes the pre-Keychain pin copies of EVERY device. True only when a re-read finds none left.
    private func removeAllLegacyCopies() -> Bool {
        for defaults in legacyStores {
            for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("trusted.") { defaults.removeObject(forKey: key) }
            defaults.removeObject(forKey: Self.legacyIDList)
        }
        return legacyStores.allSatisfy { defaults in
            defaults.stringArray(forKey: Self.legacyIDList) == nil && !defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix("trusted.") }
        }
    }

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
        trustClock += 1; trustEpoch = trustClock; trustChangedAt = [:]      // a reload invalidates every generation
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
            devicesByID = decoded.filter { id, device in id == device.id && Self.isStorable(id: id, identityKey: device.identityKey) }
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
        let saved = save()
        if !saved || result != .refreshed(deviceID: storedID) { noteTrustChange(storedID) }   // a refresh with the same key keeps sessions valid at the use gate (QR Accept still ends them: commitQrPin)
        guard saved else {
            devicesByID[storedID] = previous
            return .failed
        }
        return result
    }

    @discardableResult
    func remember(deviceID: String, name: String, identityKey: String) -> Bool {
        guard !name.isEmpty, Self.isStorable(id: deviceID, identityKey: identityKey) else { return false }
        guard lock == nil, !isRevocationPending(deviceID) else { return false } // finish the Forget first (N4)
        let previous = devicesByID[deviceID]
        if var existing = previous, existing.identityKey == identityKey {
            existing.name = name
            devicesByID[deviceID] = existing
        } else {
            devicesByID[deviceID] = MacTrustedDevice(id: deviceID, name: name, identityKey: identityKey)
            noteTrustChange(deviceID)
        }
        return saveOrRestore(deviceID, previous: previous)
    }

    /// Writes the registry; when that fails the record goes back to what it was, so memory never claims more than the Keychain holds.
    private func saveOrRestore(_ id: String, previous: MacTrustedDevice?) -> Bool {
        guard save() else {
            devicesByID[id] = previous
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
        return saveOrRestore(deviceID, previous: previous)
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
        noteTrustChange(deviceID)                       // whatever the Keychain does next: nothing trusted before a Forget stays valid after it
        removeLegacyCopies(of: deviceID)
        guard save() else { return false } // refused while locked: the blob is never rewritten from an unread state
        devicePurge?(deviceID)                          // S-1: the grants are gone BEFORE the entry is, so a crash here is finished at the next launch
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
            if let ids = defaults.stringArray(forKey: Self.legacyIDList) {
                let kept = ids.filter { !Self.sameDevice($0, deviceID) }
                if kept.count != ids.count { defaults.set(kept, forKey: Self.legacyIDList) }
            }
        }
    }

    /// The same device, exact or by UUID value.
    static func sameDevice(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard let x = UUID(uuidString: a), let y = UUID(uuidString: b) else { return false }
        return x == y
    }

    /// Moves the pins a release before the Keychain left in UserDefaults into the registry, then deletes those copies. A device
    /// whose Forget is pending, a record that is not a pin and an unreadable trust state import nothing.
    private func migrateDefaults(_ defaults: UserDefaults, revoked: Set<String>) {
        guard lock == nil else { return }
        var imported: [String] = []
        for id in defaults.stringArray(forKey: Self.legacyIDList) ?? [] where !revoked.contains(where: { Self.sameDevice($0, id) }) {
            let keyField = Self.legacyField(id, "identityKey"), nameField = Self.legacyField(id, "name")
            guard let identityKey = defaults.string(forKey: keyField), Self.isStorable(id: id, identityKey: identityKey) else { continue }
            let name = defaults.string(forKey: nameField)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            devicesByID[id] = MacTrustedDevice(id: id, name: name.isEmpty ? "Unknown device" : name, identityKey: identityKey)
            noteTrustChange(id)
            imported += [keyField, nameField]
        }
        guard !imported.isEmpty, save() else { return }
        imported.forEach(defaults.removeObject(forKey:))
        defaults.removeObject(forKey: Self.legacyIDList)
    }

    private func save() -> Bool {
        // An unreadable trust state is never overwritten.
        guard lock == nil, let data = try? JSONEncoder().encode(devicesByID) else { return false }
        return persist?(data) ?? keychain.write(service: service, account: account, data: data)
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
