import XCTest

/// The adapter layer handles the exporter, signatures, a PKCS#12 and its password: it must contain no logging at all.
@available(macOS 15.0, *)
final class LoggingScanTests: XCTestCase {
    func testNoLoggingCallAnywhereInTheAdapterSources() throws {
        let directory = repositoryFile("platform/macos/tls-transport/Sources/TelunTlsTransport")
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThanOrEqual(files.count, 4)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for call in ["print(", "NSLog(", "debugPrint(", "os_log", "Logger(", "dump(", "fputs(", "FileHandle.standardError"] { XCTAssertFalse(text.contains(call), "\(file.lastPathComponent) must not call \(call)") }
        }
    }
}
