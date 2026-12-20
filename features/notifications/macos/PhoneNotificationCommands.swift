import Foundation

/// What this Mac asks of the phone about a notification it mirrors: dismiss it, press one of its buttons, answer it.
/// Each builds the payload only when everything in it is within the protocol's bounds; the sending is Pairing's.
enum PhoneNotificationCommands {
    static let maxNotificationIDLength = 512
    static let maxReplyLength = 4_096

    private struct Reference: Encodable {
        let notificationId: String
    }

    private struct Action: Encodable {
        let notificationId: String
        let actionToken: String
        let replyText: String?
        let route: String?
    }

    /// `notifications.dismiss` for one notification.
    static func dismiss(_ notificationID: String) -> Data? {
        guard isUsable(notificationID) else { return nil }
        return try? JSONEncoder().encode(Reference(notificationId: notificationID))
    }

    /// `notifications.action`: a button (token from the phone's own list), with the text of a reply or the audio
    /// route chosen for a call.
    static func action(notificationID: String, actionToken: String, replyText: String?, route: String?) -> Data? {
        guard isUsable(notificationID),
              NotificationCenterContent.isActionToken(actionToken),
              (replyText?.count ?? 0) <= maxReplyLength,
              isValidAudioRoute(route) else { return nil }
        return try? JSONEncoder().encode(Action(notificationId: notificationID, actionToken: actionToken, replyText: replyText, route: route))
    }

    private static func isUsable(_ notificationID: String) -> Bool {
        !notificationID.isEmpty && notificationID.count <= maxNotificationIDLength
    }
}
