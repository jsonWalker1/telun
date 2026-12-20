import Foundation

/// Runs one AppleScript through `osascript` and returns what it printed.
enum OsaScript {
    static let timeout: TimeInterval = 4

    /// nil when it could not start, did not finish in `timeout`, failed, or printed more than `limit` bytes.
    static func run(_ source: String, limit: Int = 8_192) -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        defer { watchdog.cancel() }

        var printed = Data()
        while let chunk = try? output.fileHandleForReading.read(upToCount: 8_192), !chunk.isEmpty {
            printed.append(chunk)
            if printed.count > limit {
                output.fileHandleForReading.closeFile()
                process.terminate()
                process.waitUntilExit()
                return nil
            }
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: printed, encoding: .utf8)?.trimmingCharacters(in: .newlines)
    }
}
