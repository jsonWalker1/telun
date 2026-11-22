import AppKit
import ApplicationServices
import Foundation
import UniformTypeIdentifiers

/// "Send the file you're working on" (ux 2026-11-22, the user's own case: a CV just edited, leaving
/// now, not in any cloud). Shown only on this Mac when the notch opens; nothing is sent until the
/// user clicks Send.
struct SuggestedFile: Equatable {
    let url: URL
    /// The app that has it open (nil: found as the most recently edited file).
    let appName: String?
    let size: Int64
    let modified: Date
    /// A Pages, Numbers or Keynote document: the phone can't open it, so it goes as a Word, Excel or
    /// PowerPoint copy the app exports, which Google Docs, Sheets and Slides open and edit (user
    /// 2026-11-22: a CV written in Pages should open in Google Docs).
    var export: FileSuggester.Export? { FileSuggester.exports[url.pathExtension.lowercased()] }

    var name: String { url.lastPathComponent }
    /// What the phone gets: "CV.docx" for a Pages document, else the file's own name.
    var sentName: String { export.map { url.deletingPathExtension().lastPathComponent + "." + $0.fileExtension } ?? name }
    static let largeBytes: Int64 = 100 * 1024 * 1024
}

enum FileSuggester {
    /// Recently edited files older than this are not suggested (an open document always is).
    static let window: TimeInterval = 2 * 60 * 60

    /// Up to [limit] files (ux 2026-11-22: three chips): the document open in the frontmost app
    /// first (only with Accessibility already allowed, never asked for here), then the most
    /// recently edited files in Desktop, Documents, Downloads or iCloud Drive.
    @MainActor
    static func suggestions(excluding folders: [URL], limit: Int = 3) async -> [SuggestedFile] {
        var files: [SuggestedFile] = []
        if let open = frontmostDocument(), let file = suggestable(open.url, appName: open.app, excluding: folders, anyAge: true) {
            files.append(file)
        }
        for file in await recentlyEdited(excluding: folders, limit: limit) where !files.contains(where: { $0.url == file.url }) {
            files.append(file)
        }
        return Array(files.prefix(limit))
    }

    /// AXDocument of the focused window: the file Preview, Pages, Word, TextEdit… have open.
    @MainActor
    private static func frontmostDocument() -> (url: URL, app: String?)? {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else { return nil }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window else { return nil }
        var document: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window as! AXUIElement, kAXDocumentAttribute as CFString, &document) == .success,
              let path = document as? String, let url = URL(string: path), url.isFileURL else { return nil }
        return (url, app.localizedName)
    }

    /// The newest file edited in the last [window] in Desktop, Documents, Downloads or iCloud Drive,
    /// found by walking the folders (Spotlight proved unreliable: a just-saved Pages document was not
    /// indexed at all). Bounded in depth and entries, off the main thread.
    private static func recentlyEdited(excluding folders: [URL], limit: Int) async -> [SuggestedFile] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let roots = ["Desktop", "Documents", "Downloads", "Library/Mobile Documents"].map { home.appendingPathComponent($0, isDirectory: true) }
        return await Task.detached(priority: .userInitiated) { newest(in: roots, excluding: folders, limit: limit) }.value
    }

    /// The [limit] newest files edited in the last [window] under [roots], newest first.
    static func newest(in roots: [URL], excluding folders: [URL], limit: Int = 1, now: Date = Date(),
                       maxDepth: Int = 4, maxEntries: Int = 20_000) -> [SuggestedFile] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isPackageKey, .isDirectoryKey, .contentModificationDateKey]
        let excluded = folders.map { $0.standardizedFileURL.path }
        var best: [(url: URL, modified: Date)] = []
        var seen = 0
        for root in roots {
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in walker {
                seen += 1
                if seen > maxEntries { break }
                let path = url.standardizedFileURL.path
                if excluded.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { walker.skipDescendants(); continue }
                if walker.level > maxDepth { walker.skipDescendants(); continue }
                guard let values = try? url.resourceValues(forKeys: Set(keys)),
                      let modified = values.contentModificationDate, now.timeIntervalSince(modified) <= window else { continue }
                let candidate = values.isRegularFile == true || (values.isPackage == true && exports[url.pathExtension.lowercased()] != nil)
                guard candidate, best.count < limit * 4 || modified > best.last!.modified else { continue }
                best.append((url, modified))
                best.sort { $0.modified > $1.modified }
                if best.count > limit * 4 { best.removeLast() }
            }
        }
        return Array(best.compactMap { suggestable($0.url, appName: nil, excluding: folders, anyAge: false, now: now) }.prefix(limit))
    }

    /// A plain file of the user's: no folder or package (a .pages bundle), app, hidden file, Telun's
    /// own received files, or anything under Library.
    static func suggestable(_ url: URL, appName: String?, excluding folders: [URL], anyAge: Bool, now: Date = Date()) -> SuggestedFile? {
        let path = url.standardizedFileURL.path
        if folders.contains(where: { path.hasPrefix($0.standardizedFileURL.path + "/") }) { return nil }
        let components = url.pathComponents
        let inICloudDrive = zip(components, components.dropFirst()).contains { $0 == "Library" && $1 == "Mobile Documents" }
        if components.contains(where: { $0.hasPrefix(".") }) || (components.contains("Library") && !inICloudDrive) { return nil }
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey, .totalFileAllocatedSizeKey]) else { return nil }
        // A plain file, or an iWork document (a package the app exports as an Office file).
        let iWork = exports[url.pathExtension.lowercased()] != nil
        guard values.isRegularFile == true && values.isPackage != true || iWork && values.isPackage == true else { return nil }
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .application) == true { return nil }
        let modified = values.contentModificationDate ?? .distantPast
        if !anyAge, now.timeIntervalSince(modified) > window { return nil }
        return SuggestedFile(url: url, appName: appName, size: Int64(values.fileSize ?? values.totalFileAllocatedSize ?? 0), modified: modified)
    }

    /// How an iWork document travels: its app, the AppleScript export format, the Office extension.
    struct Export: Equatable {
        let app: String
        let format: String
        let fileExtension: String
        /// "Word", "Excel", "PowerPoint" for the row.
        let kind: String
    }

    static let exports: [String: Export] = [
        "pages": Export(app: "Pages", format: "Microsoft Word", fileExtension: "docx", kind: "Word"),
        "numbers": Export(app: "Numbers", format: "Microsoft Excel", fileExtension: "xlsx", kind: "Excel"),
        "key": Export(app: "Keynote", format: "Microsoft PowerPoint", fileExtension: "pptx", kind: "PowerPoint"),
    ]

    /// Exports an iWork document to its Office format in a temporary folder through its own app
    /// (Automation: macOS asks once per app). nil when the app refuses or isn't there.
    static func exportCopy(_ file: SuggestedFile) async -> URL? {
        guard let export = file.export else { return nil }
        let app = export.app
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Telun-export-\(UUID().uuidString)", isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        let out = folder.appendingPathComponent(file.sentName)
        func quoted(_ path: String) -> String { "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        let script = """
        tell application "\(app)"
            set d to open (POSIX file \(quoted(file.url.path)))
            export d to (POSIX file \(quoted(out.path))) as \(export.format)
        end tell
        """
        return await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", script]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { done in
                continuation.resume(returning: done.terminationStatus == 0 && FileManager.default.fileExists(atPath: out.path) ? out : nil)
            }
            if (try? process.run()) == nil { continuation.resume(returning: nil) }
        }
    }

    /// "Open in Preview · 2.4 MB · edited 3 min ago" (· "Large file — may take a while").
    static func subtitle(_ file: SuggestedFile, now: Date = Date()) -> String {
        var parts: [String] = []
        if let app = file.appName { parts.append("Open in \(app)") }
        if let export = file.export { parts.append("sends a \(export.kind) copy") } else { parts.append(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file)) }
        let minutes = Int(now.timeIntervalSince(file.modified) / 60)
        parts.append(minutes < 1 ? "edited just now" : minutes < 60 ? "edited \(minutes) min ago" : "edited \(minutes / 60) h ago")
        if file.size > SuggestedFile.largeBytes { parts.append("Large file — may take a while") }
        return parts.joined(separator: " · ")
    }
}
