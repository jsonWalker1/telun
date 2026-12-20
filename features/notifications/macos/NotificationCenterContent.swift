import Foundation
import UniformTypeIdentifiers
import UserNotifications

/// How one mirrored phone notification looks in macOS Notification Center. Only the look: whether it is shown at all,
/// and the notch, are decided elsewhere.
enum NotificationCenterContent {
    static let phoneCategory = "bridgey.android.notification"

    /// Title, text, thread, category and the identifiers a click needs, without the icon attachment.
    /// [alert]: the domain's decision; a silent update or a resync carries no sound.
    static func make(_ payload: RemoteNotificationPayload, deviceID: String, alert: Bool, category: String) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        let isCall = payload.callType != nil
        content.title = isCall ? remoteCallStatusTitle(payload.callType) : payload.applicationName
        content.subtitle = payload.title
        content.body = isCall ? remoteCallDetail(payload.text, type: payload.callType) : payload.text
        content.categoryIdentifier = category
        // One thread per phone notification, so a repeated one (the same WhatsApp conversation) groups under it.
        content.threadIdentifier = remoteNotificationRequestIdentifier(deviceID: deviceID, notificationID: payload.notificationId)
        content.sound = alert ? .default : nil
        let resync = payload.resync == true
        if resync { content.interruptionLevel = .passive }
        var info: [String: Any] = [
            "androidPackage": payload.packageName,
            "androidNotificationId": payload.notificationId,
            "androidDeviceId": deviceID,
            "resync": resync,
        ]
        // Read back only by the launch adoption (transition 11): a call is not a message of the notch.
        if isCall { info["androidKind"] = "call" }
        if let conversationID = payload.conversationId, !conversationID.isEmpty, conversationID.count <= 256 {
            info["androidConversationId"] = conversationID // for {conversationId} URL rules
        }
        content.userInfo = info
        return content
    }

    /// The buttons the phone offered: at most four, each with a 64-hex token and a short title; a reply action takes text.
    static func actions(for payload: RemoteNotificationPayload) -> [UNNotificationAction] {
        let valid = (payload.actions ?? []).compactMap { action -> UNNotificationAction? in
            guard isActionToken(action.actionToken), !action.title.isEmpty, action.title.count <= 64 else { return nil }
            if action.allowsReply {
                return UNTextInputNotificationAction(identifier: action.actionToken, title: action.title, options: [],
                                                     textInputButtonTitle: "Send", textInputPlaceholder: "Reply")
            }
            return UNNotificationAction(identifier: action.actionToken, title: action.title, options: [])
        }
        return Array(valid.prefix(4))
    }

    static func isActionToken(_ value: String) -> Bool {
        value.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
    }

    /// The app icon as a file of its own. Notification Center MOVES an attachment's file into its data store on add(),
    /// so a file shared between posts is gone for every concurrent or later post of the same app ("Failed to move
    /// attachment file into data store"), and a failed add() of a replacement also drops the notification it was
    /// replacing. Every post therefore gets its own copy.
    static func iconAttachment(for payload: RemoteNotificationPayload) -> UNNotificationAttachment? {
        guard let data = remoteNotificationIconData(payload.applicationIcon),
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let directory = caches.appendingPathComponent("Bridgey/NotificationIcons", isDirectory: true)
        let file = directory.appendingPathComponent(
            remoteNotificationIconFileName(packageName: payload.packageName, data: data, uniqueSuffix: UUID().uuidString)
        )
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            return try UNNotificationAttachment(identifier: "android-app-icon", url: file,
                                                options: [UNNotificationAttachmentOptionsTypeHintKey: UTType.png.identifier])
        } catch {
            try? FileManager.default.removeItem(at: file)
            NSLog("PLUGIN notification icon attachment failed package=%@ error=%@", payload.packageName, String(describing: error))
            return nil
        }
    }
}

/// The notification categories registered with the system: the fixed ones (the phone's plain category, received
/// files) and one per phone notification that has buttons. Only the latest `maxDynamic` of the latter are kept, oldest
/// out first; the fixed ones are never evicted.
final class NotificationCategoryBook {
    static let maxDynamic = 128

    private var fixed: [String: UNNotificationCategory] = [:]
    private var dynamic: [UNNotificationCategory] = []
    private let publish: (Set<UNNotificationCategory>) -> Void

    init(publish: @escaping (Set<UNNotificationCategory>) -> Void = { UNUserNotificationCenter.current().setNotificationCategories($0) }) {
        self.publish = publish
    }

    func category(withIdentifier id: String) -> UNNotificationCategory? {
        fixed[id] ?? dynamic.last { $0.identifier == id }
    }

    /// Registers the fixed categories, once, at start.
    func installFixed(_ categories: [UNNotificationCategory]) {
        categories.forEach { fixed[$0.identifier] = $0 }
        publishAll()
    }

    /// The category for this notification's buttons (registered now), or the plain phone category when it has none.
    func identifier(for payload: RemoteNotificationPayload, deviceID: String) -> String {
        let actions = NotificationCenterContent.actions(for: payload)
        guard !actions.isEmpty else { return NotificationCenterContent.phoneCategory }
        let id = remoteNotificationCategoryIdentifier(deviceID: deviceID, notificationID: payload.notificationId,
                                                      actionTokens: actions.map(\.identifier))
        dynamic.removeAll { $0.identifier == id }
        dynamic.append(UNNotificationCategory(identifier: id, actions: actions, intentIdentifiers: [], options: [.customDismissAction]))
        if dynamic.count > Self.maxDynamic { dynamic.removeFirst(dynamic.count - Self.maxDynamic) }
        publishAll()
        return id
    }

    private func publishAll() {
        publish(Set(fixed.values).union(dynamic))
    }
}
