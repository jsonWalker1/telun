import Foundation

// PROD-10 NOTCH STACK (2026-11-23): what is in the phone's notification shade right now, for the
// notch overview. Not a history and never a source of truth: since the RemoteNotification domain
// (2026-11-30) it is a projection, rebuilt from NotificationDomain's visible messages. Nothing is
// stored on disk. Calls are not in it (the call card shows them).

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
    /// Spec §5: `unverified` = the phone had it when last confirmed; it may be gone there now.
    var presence: NotificationPresence = .confirmed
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

    /// The notch projection of [domain]: its visible messages (I8), newest phone post time on top.
    init(projecting domain: NotificationDomain) {
        let messages = domain.visibleReplicas.filter { $0.kind == .message }
            .sorted { ($0.revision ?? 0, $0.identity.deviceID, $0.identity.notificationID) < ($1.revision ?? 0, $1.identity.deviceID, $1.identity.notificationID) }
        for replica in messages { upsert(PhoneNotification(projecting: replica)) }
    }

    init() {}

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

    /// TLN-0017 (ux 2026-11-29): one section per phone, groups never merged across phones. The
    /// selected phone first, then by each phone's newest message: the selector orders, never hides.
    func sections(selected: String?) -> [PhoneNotificationSection] {
        var order: [String] = []
        var byDevice: [String: [PhoneNotificationGroup]] = [:]
        for group in groups {
            let deviceID = group.newest.deviceID
            if byDevice[deviceID] == nil { order.append(deviceID) }
            byDevice[deviceID, default: []].append(group)
        }
        if let selected, let index = order.firstIndex(of: selected) { order.insert(order.remove(at: index), at: 0) }
        return order.map { PhoneNotificationSection(deviceID: $0, groups: byDevice[$0]!) }
    }
}

extension PhoneNotification {
    init(projecting replica: RemoteNotification) {
        let content = replica.content
        self.init(
            id: remoteNotificationRequestIdentifier(deviceID: replica.identity.deviceID, notificationID: replica.identity.notificationID),
            deviceID: replica.identity.deviceID,
            notificationID: replica.identity.notificationID,
            packageName: content.packageName,
            applicationName: content.applicationName,
            title: content.title,
            text: content.text,
            conversationID: content.conversationID,
            // The phone's post time: a reconnect re-posts everything and must not reorder the stack.
            // Unknown (adopted at launch) sorts as the oldest.
            postedAt: Date(timeIntervalSince1970: TimeInterval(replica.revision ?? 0) / 1_000),
            openToken: replica.actions.first { $0.title == "Open" && !$0.allowsReply }?.token,
            replyToken: replica.actions.first(where: \.allowsReply)?.token,
            presence: replica.presence
        )
    }
}

/// TLN-0017: one phone's part of the notch stack.
struct PhoneNotificationSection: Identifiable, Equatable {
    let deviceID: String
    let groups: [PhoneNotificationGroup]
    var id: String { deviceID }
    var count: Int { groups.reduce(0) { $0 + $1.items.count } }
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
