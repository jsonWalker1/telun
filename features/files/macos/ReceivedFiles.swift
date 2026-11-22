import AppKit
import CoreServices
import Foundation
import UniformTypeIdentifiers
import UserNotifications

/// The product name shown to the user. One constant, so a later rename is a one-line change.
enum ProductName {
    static let display = "Telun"
}

/// Text chosen by the peer (a file name, a device name) shown on this Mac: one line, no control,
/// bidi or zero-width characters, so a name cannot break a line or hide its real extension.
enum PeerText {
    static func clean(_ text: String) -> String {
        let scalars = text.unicodeScalars.filter { scalar in
            let value = scalar.value
            if value < 0x20 || (0x7F...0x9F).contains(value) { return false }
            if (0x200B...0x200F).contains(value) || (0x202A...0x202E).contains(value) || (0x2066...0x2069).contains(value) { return false }
            if value == 0xFEFF || value == 0x2028 || value == 0x2029 { return false }
            return true
        }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
    }

    static let deviceNameLimit = 64
    static let unknownDevice = "Unknown device"

    static func deviceName(_ name: String) -> String {
        let cleaned = String(clean(name).prefix(deviceNameLimit))
        return cleaned.isEmpty ? unknownDevice : cleaned
    }

    /// The UTF-8 length of a received file name: NAME_MAX (255 bytes) minus ".bridgey-part" and
    /// the " 10000" a duplicate may get.
    static let fileNameByteLimit = 230

    /// The last path component only, cleaned and cut to `fileNameByteLimit` bytes, keeping the extension.
    static func fileName(_ name: String) -> String {
        let leaf = clean((name as NSString).lastPathComponent)
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        guard !leaf.isEmpty, leaf != ".", leaf != ".." else { return "file" }
        guard leaf.utf8.count > fileNameByteLimit else { return leaf }
        let ext = (leaf as NSString).pathExtension
        let suffix = ext.isEmpty || ext.utf8.count > 16 ? "" : ".\(ext)"
        var stem = suffix.isEmpty ? leaf : (leaf as NSString).deletingPathExtension
        while stem.utf8.count + suffix.utf8.count > fileNameByteLimit { stem.removeLast() }
        return stem.isEmpty ? "file" : stem + suffix
    }
}

/// M1: a received file is marked like a download, so a received app or script hits Gatekeeper and
/// Finder's Get Info says where it came from.
enum ReceivedFileMetadata {
    static let quarantineAttribute = "com.apple.quarantine"
    static let whereFromsAttribute = "com.apple.metadata:kMDItemWhereFroms"

    static func quarantineProperties() -> [String: Any] {
        [
            kLSQuarantineAgentNameKey as String: ProductName.display,
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
        ]
    }

    /// One string, no addresses, IDs or paths. The device name travels with every copy of the file.
    static func whereFrom(deviceName: String) -> String {
        "\(ProductName.display) — \(PeerText.deviceName(deviceName))"
    }

    static func whereFromsData(deviceName: String) throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: [whereFrom(deviceName: deviceName)],
            format: .binary,
            options: 0
        )
    }

    static func isQuarantined(_ url: URL) -> Bool {
        getxattr(url.path, quarantineAttribute, nil, 0, 0, XATTR_NOFOLLOW) > 0
    }

    /// Quarantine is required and read back (a volume may drop it silently); Where from is best effort.
    static func mark(_ url: URL, from deviceName: String) throws {
        var values = URLResourceValues()
        values.quarantineProperties = quarantineProperties()
        var target = url
        try target.setResourceValues(values)
        guard isQuarantined(url) else { throw CocoaError(.fileWriteUnknown) }
        do {
            let data = try whereFromsData(deviceName: deviceName)
            let result = data.withUnsafeBytes { bytes in
                setxattr(url.path, whereFromsAttribute, bytes.baseAddress, bytes.count, 0, XATTR_NOFOLLOW)
            }
            if result != 0 { NSLog("PLUGIN file where-from not set errno=%d", errno) }
        } catch {
            NSLog("PLUGIN file where-from not encoded: %@", String(describing: error))
        }
    }
}

/// M1: files received from one device within a short window share one notification
/// ("3 files" / "From Galaxy S23") instead of opening Finder for each of them.
struct ReceivedFilesBatch: Equatable {
    static let window: TimeInterval = 10
    /// One file that may be opened from the notification.
    static let openableCategory = "bridgey.files.received.one"
    /// A batch, or one file that runs code: Show in Finder only.
    static let revealCategory = "bridgey.files.received.many"
    static let showAction = "bridgey.files.show"
    static let openAction = "bridgey.files.open"
    static let userInfoKey = "receivedFiles"

    /// A received file pinned to its inode, so a stale notification never opens a later file that
    /// reused the name.
    struct File: Equatable {
        let url: URL
        let identity: String

        init(url: URL, identity: String) {
            self.url = url
            self.identity = identity
        }

        init?(_ url: URL) {
            guard let identity = Self.identity(of: url) else { return nil }
            self.init(url: url, identity: identity)
        }

        /// device:inode of the file itself; nil for a symlink or a missing file.
        static func identity(of url: URL) -> String? {
            var info = stat()
            guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
            return "\(info.st_dev):\(info.st_ino)"
        }
    }

    let identifier: String
    let deviceID: String
    private(set) var files: [File]
    private(set) var lastAt: TimeInterval

    /// The batch this file joins: the current one while it is fresh and from the same device,
    /// otherwise a new one.
    static func adding(_ file: File, deviceID: String, at now: TimeInterval, to current: ReceivedFilesBatch?,
                       identifier: () -> String = { "bridgey.received.\(UUID().uuidString)" }) -> ReceivedFilesBatch {
        if var batch = current, batch.deviceID == deviceID, now - batch.lastAt <= window, now >= batch.lastAt {
            batch.files.append(file)
            batch.lastAt = now
            return batch
        }
        return ReceivedFilesBatch(identifier: identifier(), deviceID: deviceID, files: [file], lastAt: now)
    }

    var title: String { files.count == 1 ? files[0].url.lastPathComponent : "\(files.count) files" }
    func body(deviceName: String) -> String { "From \(PeerText.deviceName(deviceName))" }
    var categoryIdentifier: String {
        files.count == 1 && !Self.runsCode(files[0].url) ? Self.openableCategory : Self.revealCategory
    }
    var userInfo: [String: Any] { [Self.userInfoKey: files.map { ["path": $0.url.path, "id": $0.identity] }] }

    static var categories: [UNNotificationCategory] {
        let show = UNNotificationAction(identifier: showAction, title: "Show in Finder", options: [.foreground])
        let open = UNNotificationAction(identifier: openAction, title: "Open", options: [.foreground])
        return [
            UNNotificationCategory(identifier: openableCategory, actions: [show, open], intentIdentifiers: []),
            UNNotificationCategory(identifier: revealCategory, actions: [show], intentIdentifiers: []),
        ]
    }

    private static let codeExtensions: Set<String> = [
        "app", "command", "tool", "sh", "bash", "zsh", "csh", "pkg", "mpkg", "dmg", "terminal", "workflow",
        "scpt", "scptd", "applescript", "action", "jar", "py", "pl", "rb", "js", "prefpane", "saver", "webloc",
        "inetloc", "fileloc",
    ]

    /// Files that run code or point elsewhere when opened: never opened from a notification.
    static func runsCode(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if codeExtensions.contains(ext) { return true }
        guard let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .executable) || type.conforms(to: .script) || type.conforms(to: .applicationBundle)
    }

    /// The files of a clicked notification that are still the files received (same inode, plain file).
    static func existingFiles(from userInfo: [AnyHashable: Any]) -> [URL]? {
        guard let entries = userInfo[userInfoKey] as? [[String: String]] else { return nil }
        return entries.compactMap { entry in
            guard let path = entry["path"], let identity = entry["id"] else { return nil }
            let url = URL(fileURLWithPath: path)
            return File.identity(of: url) == identity ? url : nil
        }
    }

    /// The body and Show in Finder reveal the files. Open opens one file with its default app, and
    /// only while it is still quarantined and does not run code; otherwise it is revealed.
    static func handle(actionIdentifier: String, files: [URL]) {
        guard !files.isEmpty else { return }
        if actionIdentifier == openAction, files.count == 1, !runsCode(files[0]), ReceivedFileMetadata.isQuarantined(files[0]) {
            NSWorkspace.shared.open(files[0])
        } else if actionIdentifier == UNNotificationDefaultActionIdentifier || actionIdentifier == showAction || actionIdentifier == openAction {
            NSWorkspace.shared.activateFileViewerSelecting(files)
        }
    }
}

/// The panel's "Recently Received": the last files that came from a phone, newest first, so they
/// can be dragged out to wherever they are needed (photo sync files are not listed).
struct RecentFile: Equatable, Identifiable {
    let url: URL
    let from: String
    let at: Date
    /// The device it came from; its files within [ReceivedFilesBatch.window] of each other share a
    /// batch, as the received-files notification does (ux 2026-11-22: one stack per batch).
    var deviceID: String = ""
    var batch: String = ""

    var id: String { url.path }
    var name: String { url.lastPathComponent }
}

/// One batch of received files, newest first: a stack tile in the notch when it holds several.
struct RecentGroup: Equatable, Identifiable {
    let id: String
    let files: [RecentFile]

    var newest: RecentFile { files[0] }
    var start: Date { files.map(\.at).min() ?? newest.at }
    var urls: [URL] { files.map(\.url) }
    var label: String { RecentFiles.label(urls) }
}

enum RecentFiles {
    /// Kept files; the notch shows the newest groups and "N more" for the rest.
    static let limit = 100
    /// Groups the notch shows before "N more".
    static let visibleGroups = 6
    /// Files a bulk Open may open at once (each must also pass [canOpen]).
    static let openLimit = 20

    /// [continuing]: the device's previous file finished while more of its files were still coming,
    /// so this one belongs to the same batch however long it took (large photos take longer than
    /// the window; user 2026-11-22: ten photos split into stacks of three).
    static func adding(_ file: RecentFile, to list: [RecentFile], continuing: Bool = false, grouping: Bool = true) -> [RecentFile] {
        var file = file
        let rest = list.filter { $0.url != file.url }
        if !grouping {
            file.batch = UUID().uuidString
        } else if let last = rest.first(where: { $0.deviceID == file.deviceID }), !last.batch.isEmpty, file.at >= last.at,
           continuing || file.at.timeIntervalSince(last.at) <= ReceivedFilesBatch.window {
            file.batch = last.batch
        } else if file.batch.isEmpty {
            file.batch = UUID().uuidString
        }
        var kept = [file] + rest
        // Over the limit the oldest whole batch goes; a batch is never split while another remains.
        while kept.count > limit, let oldest = kept.last?.batch, kept.contains(where: { $0.batch != oldest }) {
            kept.removeAll { $0.batch == oldest }
        }
        return Array(kept.prefix(limit))
    }

    /// Only files still where they were saved (moved or deleted ones drop out).
    static func existing(_ list: [RecentFile]) -> [RecentFile] {
        list.filter { FileManager.default.fileExists(atPath: $0.url.path) }
    }

    /// Batches, newest first by when they started (a batch still growing does not jump).
    static func groups(_ list: [RecentFile]) -> [RecentGroup] {
        var order: [String] = []
        var files: [String: [RecentFile]] = [:]
        for file in list {
            let key = file.batch.isEmpty ? file.url.path : file.batch
            if files[key] == nil { order.append(key) }
            files[key, default: []].append(file)
        }
        return order.map { RecentGroup(id: $0, files: files[$0]!) }.sorted { $0.start > $1.start }
    }

    /// "12 photos", "3 videos", "5 items" (photos and videos), "4 files"; one file: its name.
    static func label(_ urls: [URL]) -> String {
        if urls.count == 1 { return urls[0].lastPathComponent }
        let types = urls.map { UTType(filenameExtension: $0.pathExtension.lowercased()) }
        let images = types.allSatisfy { $0?.conforms(to: .image) == true }
        let videos = types.allSatisfy { $0?.conforms(to: .audiovisualContent) == true }
        let media = types.allSatisfy { $0?.conforms(to: .image) == true || $0?.conforms(to: .audiovisualContent) == true }
        let noun = images ? "photos" : videos ? "videos" : media ? "items" : "files"
        return "\(urls.count) \(noun)"
    }

    /// Open is offered for several files only when each one may be opened on its own (quarantined,
    /// runs no code; ReceivedFilesBatch.handle) and there are at most [openLimit].
    static func canOpen(_ urls: [URL]) -> Bool {
        !urls.isEmpty && urls.count <= openLimit &&
            urls.allSatisfy { !ReceivedFilesBatch.runsCode($0) && ReceivedFileMetadata.isQuarantined($0) }
    }
}
