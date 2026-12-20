import Foundation

/// One notification the Mac has shown, kept so it can be looked up later (Settings → Notification history).
struct NotificationHistoryItem: Codable, Identifiable, Equatable {
    let id: String
    let packageName: String
    let applicationName: String
    let title: String
    let text: String
    let receivedAt: Date
    /// The phone it came from, so Forget removes it (spec transition 15). Nil in items saved before 2026-11-30, which
    /// therefore stay until they age out.
    var deviceId: String?
}

/// What the history keeps: the newest `maximumItems` of the last `maximumAge`, one item per notification id. Pure.
enum NotificationHistoryRules {
    static let maximumItems = 200
    static let maximumAge: TimeInterval = 7 * 24 * 60 * 60

    /// `items` without what is too old, newest first, cut to the limit.
    static func pruned(_ items: [NotificationHistoryItem], now: Date) -> [NotificationHistoryItem] {
        let cutoff = now.addingTimeInterval(-maximumAge)
        let recent = items.filter { $0.receivedAt >= cutoff }.sorted { $0.receivedAt > $1.receivedAt }
        return Array(recent.prefix(maximumItems))
    }

    /// `item` first; an earlier item with the same id (the notification was updated) is replaced.
    static func adding(_ item: NotificationHistoryItem, to items: [NotificationHistoryItem], now: Date) -> [NotificationHistoryItem] {
        pruned([item] + items.filter { $0.id != item.id }, now: now)
    }

    static func removing(device deviceID: String, from items: [NotificationHistoryItem]) -> [NotificationHistoryItem] {
        items.filter { $0.deviceId != deviceID }
    }
}

/// The history on disk: one JSON file, readable by this user only.
final class NotificationHistoryStore {
    static let maximumItems = NotificationHistoryRules.maximumItems
    static let maximumAge = NotificationHistoryRules.maximumAge

    private let fileURL: URL

    init(fileURL: URL = NotificationHistoryStore.defaultFileURL()) {
        self.fileURL = fileURL
    }

    /// What is stored and still wanted; the file is rewritten if something had to go.
    func load(now: Date = Date()) -> [NotificationHistoryItem] {
        guard let data = try? Data(contentsOf: fileURL),
              let stored = try? JSONDecoder().decode([NotificationHistoryItem].self, from: data) else { return [] }
        let kept = NotificationHistoryRules.pruned(stored, now: now)
        if kept != stored { write(kept) }
        return kept
    }

    @discardableResult
    func record(_ item: NotificationHistoryItem, in current: [NotificationHistoryItem], now: Date = Date()) -> [NotificationHistoryItem] {
        let updated = NotificationHistoryRules.adding(item, to: current, now: now)
        write(updated)
        return updated
    }

    /// Forget: this phone's items go; the rest is kept as it was.
    @discardableResult
    func removeDevice(_ deviceID: String, in current: [NotificationHistoryItem]) -> [NotificationHistoryItem] {
        let remaining = NotificationHistoryRules.removing(device: deviceID, from: current)
        if remaining.count != current.count { write(remaining) }
        return remaining
    }

    func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func write(_ items: [NotificationHistoryItem]) {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(items).write(to: fileURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            NSLog("PLUGIN notification history persistence failed error=%@", String(describing: error))
        }
    }

    private static func defaultFileURL() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return support.appendingPathComponent("Bridgey/notification-history.json")
    }
}
