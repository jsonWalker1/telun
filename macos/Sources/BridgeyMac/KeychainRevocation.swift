import Foundation
import Security

// N4: the Keychain boundary and the durable revocation record. Both exist so that a read that FAILS is never
// mistaken for a read that found NOTHING: the first must stop trust decisions and writes, the second is a
// normal empty state.

/// What a Keychain read returned. `failure` is any status other than success or "not found", and also a
/// success whose payload is not data.
enum KeychainReadResult: Equatable {
    case found(Data)
    case notFound
    case failure(OSStatus)
}

/// One generic-password item, read and written synchronously with its status checked. A seam so the logic that
/// depends on its results (tombstones, trust blob) is testable against read and write failures; the system
/// implementation below is the one the app uses.
protocol KeychainItemAccess {
    func read(service: String, account: String) -> KeychainReadResult
    /// True only when the item was stored (updated, or added when it did not exist).
    func write(service: String, account: String, data: Data) -> Bool
}

struct SystemKeychainItem: KeychainItemAccess {
    func read(service: String, account: String) -> KeychainReadResult {
        var query = Self.query(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else { return .failure(errSecDecode) }
            return .found(data)
        case errSecItemNotFound:
            return .notFound
        default:
            return .failure(status)
        }
    }

    func write(service: String, account: String, data: Data) -> Bool {
        let base = Self.query(service: service, account: account)
        let status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var item = base
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        item[kSecValueData as String] = data
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func query(service: String, account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
}

/// The three outcomes of reading the revocation record. `unreadable` is never `empty`.
enum RevocationState: Equatable {
    /// Read successfully; no Forget is pending.
    case empty
    /// Read and decoded; these devices' Forgets began and are not verified complete.
    case ids(Set<String>)
    /// The read or the decoding failed. Nothing is known about pending Forgets.
    case unreadable

    var pendingIDs: Set<String> {
        if case let .ids(ids) = self { return ids }
        return []
    }
}

/// A durable record that a Forget has begun and is not yet verified complete. While an entry exists the device
/// is untrusted, whatever the trust blob still holds, so an interrupted deletion can never bring the pin back.
/// The entry carries a deviceId only (no key, no permission).
protocol RevocationStoring: AnyObject {
    func read() -> RevocationState
    /// True only when the entry is stored. False when the record is unreadable (an existing record is never
    /// overwritten blind) or the write failed. Idempotent.
    func begin(_ deviceID: String) -> Bool
    /// True only when the removal is stored or there was nothing to remove. False when unreadable or the write failed.
    func complete(_ deviceID: String) -> Bool
}

/// The production store: a second Keychain item next to the trust blob.
final class KeychainRevocationStore: RevocationStoring {
    private let keychain: KeychainItemAccess
    private let service: String
    private let account = "revoked-devices-v1"

    init(service: String, keychain: KeychainItemAccess = SystemKeychainItem()) {
        self.service = service
        self.keychain = keychain
    }

    func read() -> RevocationState {
        switch keychain.read(service: service, account: account) {
        case .notFound:
            return .empty
        case .failure:
            return .unreadable
        case let .found(data):
            guard let ids = try? JSONDecoder().decode([String].self, from: data) else { return .unreadable }
            return ids.isEmpty ? .empty : .ids(Set(ids))
        }
    }

    func begin(_ deviceID: String) -> Bool {
        switch read() {
        case .unreadable: return false
        case .empty: return store([deviceID])
        case let .ids(ids): return store(ids.union([deviceID]))
        }
    }

    func complete(_ deviceID: String) -> Bool {
        switch read() {
        case .unreadable: return false
        case .empty: return true
        case let .ids(ids):
            let remaining = ids.filter { !MacTrustRegistry.sameDevice($0, deviceID) }
            return remaining.count == ids.count ? true : store(remaining)
        }
    }

    private func store(_ ids: Set<String>) -> Bool {
        guard let data = try? JSONEncoder().encode(ids.sorted()) else { return false }
        return keychain.write(service: service, account: account, data: data)
    }
}
