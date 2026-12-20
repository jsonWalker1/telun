import CryptoKit
import Foundation

/// Names for what the Mac posts for a phone notification. A name is derived from the phone's device id and the
/// notification's id, so two phones can never collide and the same notification always lands on the same entry.
private func hexDigest(of parts: [String]) -> String {
    SHA256.hash(data: Data(parts.joined(separator: "\u{0}").utf8)).map { String(format: "%02x", $0) }.joined()
}

/// The notification request (and thread) identifier for one notification of one phone.
func remoteNotificationRequestIdentifier(deviceID: String, notificationID: String) -> String {
    "bridgey.android.\(hexDigest(of: [deviceID, notificationID]))"
}

/// The category identifier for one notification with these buttons; another set of buttons is another category.
func remoteNotificationCategoryIdentifier(deviceID: String, notificationID: String, actionTokens: [String]) -> String {
    "bridgey.android.actions.\(hexDigest(of: [deviceID, notificationID] + actionTokens))"
}

let maximumRemoteNotificationIconBytes = 20 * 1024
private let maximumRemoteNotificationIconBase64Length = 28 * 1024
private let pngSignature = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])

/// The icon bytes of a notification, or nil unless they are a PNG within the size limit.
func remoteNotificationIconData(_ encoded: String?) -> Data? {
    guard let encoded, encoded.count <= maximumRemoteNotificationIconBase64Length,
          let data = Data(base64Encoded: encoded), !data.isEmpty, data.count <= maximumRemoteNotificationIconBytes,
          data.starts(with: pngSignature) else { return nil }
    return data
}

/// A file name for an icon: the package and the bytes decide the digest; `uniqueSuffix` makes a copy of its own.
func remoteNotificationIconFileName(packageName: String, data: Data, uniqueSuffix: String? = nil) -> String {
    let digest = SHA256.hash(data: Data(packageName.utf8) + [0] + data).map { String(format: "%02x", $0) }.joined()
    return uniqueSuffix.map { "\(digest)-\($0).png" } ?? "\(digest).png"
}

/// The facts reconciliation needs from one delivered macOS notification (from its `userInfo`).
struct DeliveredRemoteNotification: Equatable {
    let requestIdentifier: String
    let androidDeviceID: String?
    let androidNotificationID: String?
}
