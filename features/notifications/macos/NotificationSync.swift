import Foundation

// BRIDGEY NOTIFICATION++ RECONCILIATION (`notifications.sync`, docs/protocol.md)

let maximumNotificationSyncIDsPerPart = 256
let maximumNotificationSyncParts = 32

/// Android's authoritative snapshot (possibly one of several parts) of every notification id it currently considers
/// eligible for forwarding.
struct NotificationSyncPayload: Codable, Equatable {
    let version: Int
    let syncId: String
    /// 1-based.
    let part: Int
    let parts: Int
    let notificationIds: [String]
}

/// Android notification ids are SHA-256 digests in lower-case hex (`notificationToken` on Android).
func isValidAndroidNotificationID(_ id: String) -> Bool {
    id.utf8.count == 64 && id.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
}

/// Structural validation. A payload failing this is an invalid message.
func isValidNotificationSyncPayload(_ payload: NotificationSyncPayload) -> Bool {
    payload.version == 1
        && (1...64).contains(payload.syncId.count)
        && (1...maximumNotificationSyncParts).contains(payload.parts)
        && (1...payload.parts).contains(payload.part)
        && payload.notificationIds.count <= maximumNotificationSyncIDsPerPart
        && payload.notificationIds.allSatisfy(isValidAndroidNotificationID)
}

/// Collects the parts of one sync per device and yields the whole snapshot only when every part has arrived. Only the
/// newest sync of a device is kept: a newer one drops an older unfinished one, which is therefore never applied (an
/// incomplete sync deletes nothing).
final class NotificationSyncAssembler {
    private struct Sync {
        let id: String
        let parts: Int
        var ids: [Int: [String]] = [:]
    }

    private var syncs: [String: Sync] = [:]

    /// The full snapshot when `payload` completes its sync, otherwise nil.
    func add(_ payload: NotificationSyncPayload, deviceID: String) -> Set<String>? {
        var sync = syncs[deviceID].flatMap { $0.id == payload.syncId && $0.parts == payload.parts ? $0 : nil }
            ?? Sync(id: payload.syncId, parts: payload.parts)
        sync.ids[payload.part] = payload.notificationIds
        guard sync.ids.count == sync.parts else {
            syncs[deviceID] = sync
            return nil
        }
        syncs[deviceID] = nil
        return Set(sync.ids.values.joined())
    }

    func reset() { syncs.removeAll() }
}
