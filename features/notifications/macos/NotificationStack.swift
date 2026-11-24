import Foundation

// PROD-10 NOTCH STACK (2026-11-23): what is in the phone's notification shade right now, for the
// notch overview. Not a history: a message dismissed on the phone goes here too (remove / sync), and
// nothing is stored on disk. Calls are not in it (the call card shows them).

struct PhoneNotification: Identifiable, Equatable {
    /// The Mac request identifier (deviceID + notificationId), as Notification Center uses.
    let id: String
    let deviceID: String
    let notificationID: String
    let packageName: String
    let applicationName: String
    /// The sender or conversation title.
    let title: String
    let text: String
    let conversationID: String?
    let postedAt: Date
    /// The phone's own "Open" action, if it has one; a reply action, if it has one.
    let openToken: String?
    let replyToken: String?
}

/// Messages of one conversation (or, without a conversation id, of one app), newest first.
struct PhoneNotificationGroup: Identifiable, Equatable {
    let id: String
    let items: [PhoneNotification]
    var newest: PhoneNotification { items[0] }
}

struct NotificationStack: Equatable {
    static let maximumItems = 100

    /// Newest first.
    private(set) var items: [PhoneNotification] = []

    /// A post replaces the earlier copy of the same notification; the newest post time is on top.
    mutating func upsert(_ item: PhoneNotification) {
        items.removeAll { $0.id == item.id }
        items.insert(item, at: items.firstIndex { $0.postedAt <= item.postedAt } ?? items.endIndex)
        if items.count > Self.maximumItems { items.removeLast(items.count - Self.maximumItems) }
    }

    mutating func remove(id: String) {
        items.removeAll { $0.id == id }
    }

    /// The phone's complete set for [deviceID]: everything of that device it no longer has goes.
    mutating func sync(deviceID: String, keeping notificationIDs: Set<String>) {
        items.removeAll { $0.deviceID == deviceID && !notificationIDs.contains($0.notificationID) }
    }

    mutating func removeDevice(_ deviceID: String) {
        items.removeAll { $0.deviceID == deviceID }
    }

    /// By conversation (two WhatsApp chats are two groups), else by app; the newest group first.
    var groups: [PhoneNotificationGroup] {
        var order: [String] = []
        var byKey: [String: [PhoneNotification]] = [:]
        for item in items {
            let key = Self.groupKey(item)
            if byKey[key] == nil { order.append(key) }
            byKey[key, default: []].append(item)
        }
        return order.map { PhoneNotificationGroup(id: $0, items: byKey[$0]!) }
    }

    static func groupKey(_ item: PhoneNotification) -> String {
        let conversation = item.conversationID.flatMap { $0.isEmpty ? nil : $0 }
        return "\(item.deviceID)|\(item.packageName)|\(conversation ?? "")"
    }
}

/// What the notch says for messages that alerted on the phone while no Mac was connected: one of
/// them as a normal moment, several as "N while away" with the app when they are all from one app
/// ("missed" stays for missed calls; ux 2026-11-23).
func missedNotificationMoment(_ missed: [(app: String, sender: String)]) -> (app: String, sender: String)? {
    guard let first = missed.first else { return nil }
    if missed.count == 1 { return first }
    let apps = Set(missed.map(\.app))
    return (app: apps.count == 1 ? first.app : "Phone", sender: "\(missed.count) while away")
}
