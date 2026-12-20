import Foundation

/// The production Swift sources of the app, wherever they live (the legacy `macos/Sources/BridgeyMac` folder, the domain folders and
/// `features/*/macos`). The source-scan tests read files through this, so moving a file between folders does not break them.
enum AppSources {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardized

    /// Same folders as `appSources` in Package.swift.
    private static var directories: [URL] {
        let fixed = ["macos/Sources/BridgeyMac", "app/macos", "ui/macos", "diagnostics/macos", "platform/macos/transport", "platform/macos/ble"]
            + ["identity", "trust", "presence", "connection", "messaging", "authorization"].map { "core/\($0)/macos" }
        let features = ((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("features").path)) ?? []).sorted()
            .map { "features/\($0)/macos" }
        return (fixed + features).map { root.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static var all: [URL] {
        directories.flatMap { dir in
            (FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? [])
                .filter { $0.pathExtension == "swift" }
        }
    }

    /// The one production file called `name`; nil when there is none or more than one.
    static func file(named name: String) -> URL? {
        let found = all.filter { $0.lastPathComponent == name }
        return found.count == 1 ? found[0] : nil
    }

    static func text(of name: String) throws -> String {
        guard let url = file(named: name) else { throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: name]) }
        return try String(contentsOf: url, encoding: .utf8)
    }
}
