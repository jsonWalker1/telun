import Foundation

/// Sending a folder (ux 2026-11-22): every file inside, each with its folder path, so the phone
/// rebuilds Download/Telun/<Folder>/… and shows the folder as one batch. Hidden files, symlinks
/// and aliases stay behind; a package (.pages, .key, .app…) goes as `<Name>.zip` in its place.
enum FolderSend {
    static let maxFiles = 1_000
    static let maxBytes: Int64 = 4 * 1024 * 1024 * 1024

    struct Item: Equatable {
        let url: URL
        /// The folder path on the phone, the sent folder's own name first ("Holiday/Day 1").
        let folder: String
    }

    enum Plan: Equatable {
        case files([Item])
        case empty
        case tooLarge(files: Int, bytes: Int64)
    }

    /// Off the main thread: walks [folder] (and zips packages into [scratch]).
    /// Zips and Pages / Numbers / Keynote exports a previous run left in the temporary folder
    /// (review 2026-11-23, S1: copies of protected documents must not linger), and Messages' video and
    /// voice-note copies (review 2026-11-24, P6). Called at launch.
    static func removeLeftoverCopies(in folder: URL = FileManager.default.temporaryDirectory) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix("Telun-folder-") || name.hasPrefix("Telun-export-") || name.hasPrefix("telun-") {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    static func plan(_ folder: URL, scratch: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("Telun-folder-\(UUID().uuidString)", isDirectory: true)) -> Plan {
        let root = folder.standardizedFileURL
        let name = root.lastPathComponent
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isAliasFileKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
            return .empty
        }
        var items: [Item] = []
        var bytes: Int64 = 0
        var packages: [(URL, String)] = []
        for case let url as URL in walker {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if values.isSymbolicLink == true || values.isAliasFile == true { continue }
            let parent = relativeFolder(of: url, in: root, name: name)
            if values.isPackage == true {
                walker.skipDescendants()
                packages.append((url, parent))
                continue
            }
            guard values.isRegularFile == true else { continue }
            items.append(Item(url: url, folder: parent))
            bytes += Int64(values.fileSize ?? 0)
            if items.count + packages.count > maxFiles || bytes > maxBytes { break }
        }
        if items.isEmpty && packages.isEmpty { return .empty }
        if items.count + packages.count > maxFiles || bytes > maxBytes {
            return .tooLarge(files: items.count + packages.count, bytes: bytes)
        }
        for (package, parent) in packages {
            guard let zip = self.zip(package, into: scratch) else { continue }
            items.append(Item(url: zip, folder: parent))
        }
        return .files(items)
    }

    /// "Holiday/Day 1" for Holiday/Day 1/photo.jpg.
    static func relativeFolder(of url: URL, in root: URL, name: String) -> String {
        let inside = url.deletingLastPathComponent().standardizedFileURL.pathComponents.dropFirst(root.pathComponents.count)
        return ([name] + inside).joined(separator: "/")
    }

    /// The whole folder as one .zip (over the limits, when the user agrees).
    static func zipWhole(_ folder: URL) -> URL? {
        zip(folder, into: FileManager.default.temporaryDirectory.appendingPathComponent("Telun-folder-\(UUID().uuidString)", isDirectory: true))
    }

    private static func zip(_ source: URL, into scratch: URL) -> URL? {
        guard (try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)) != nil else { return nil }
        let out = scratch.appendingPathComponent(source.lastPathComponent + ".zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", source.path, out.path]
        guard (try? process.run()) != nil else { return nil }
        process.waitUntilExit()
        return process.terminationStatus == 0 ? out : nil
    }
}
