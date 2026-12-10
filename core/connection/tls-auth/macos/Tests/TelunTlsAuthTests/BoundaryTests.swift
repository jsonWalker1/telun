import XCTest
@testable import TelunTlsAuth

/// The authentication boundary: only the authenticator can produce a SecureChannel.
final class BoundaryTests: XCTestCase {
    private var sourceDirectory: URL { repositoryFile("core/connection/tls-auth/macos/Sources/TelunTlsAuth") }

    func testOnlyTheAuthenticatorFileConstructsASecureChannelAndItsInitializerIsFilePrivate() throws {
        let files = try FileManager.default.contentsOfDirectory(at: sourceDirectory, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let constructs = text.contains("SecureChannel(")
            if file.lastPathComponent == "Authenticator.swift" {
                XCTAssertTrue(constructs)
                XCTAssertTrue(text.contains("fileprivate init(stream"), "the SecureChannel initializer must be fileprivate")
            } else {
                XCTAssertFalse(constructs, "\(file.lastPathComponent) must not construct a SecureChannel")
                XCTAssertFalse(text.contains(": SecureChannel"), "\(file.lastPathComponent) must not subclass or conform to SecureChannel")
            }
        }
    }

    func testTheRouterHasExactlyOneInitializerAndItTakesASecureChannel() throws {
        let text = try String(contentsOf: sourceDirectory.appendingPathComponent("Authenticator.swift"), encoding: .utf8)
        let router = text.components(separatedBy: "public final class ApplicationRouter")[1].components(separatedBy: "\n}\n")[0]
        XCTAssertEqual(router.components(separatedBy: "init(").count - 1, 1, "ApplicationRouter must have a single initializer")
        XCTAssertTrue(router.contains("public init(channel: SecureChannel)"))
    }

    func testNoSourceOfTheCoreImportsAPlatformTransport() throws {
        for file in try FileManager.default.contentsOfDirectory(at: sourceDirectory, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(text.contains("import Network"), "\(file.lastPathComponent): the core is sans-I/O")
            XCTAssertFalse(text.contains("import Security"), "\(file.lastPathComponent): the core never touches the keychain or a key store")
        }
    }

    func testNoKnownSourcesPersistenceInTheCore() throws {
        for file in try FileManager.default.contentsOfDirectory(at: sourceDirectory, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(text.contains("UserDefaults") || text.contains("FileManager") || text.contains("write(to:"), "\(file.lastPathComponent): known sources are in memory only")
        }
    }

    /// The failing-compile check: code outside the module must not be able to construct a SecureChannel.
    func testAnOutsiderCannotConstructASecureChannel() throws {
        let products = Bundle(for: BoundaryTests.self).bundleURL.deletingLastPathComponent()
        let candidates = [products, products.appendingPathComponent("Modules")]
        let found = candidates.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("TelunTlsAuth.swiftmodule").path) }
        try XCTSkipIf(found == nil, "TelunTlsAuth.swiftmodule was not found next to the test bundle: failing-compile check not run")
        let modules = found!
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tlsauth-boundary-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func typecheck(_ code: String) throws -> (status: Int32, output: String) {
            let source = dir.appendingPathComponent("Outsider.swift")
            try code.write(to: source, atomically: true, encoding: .utf8)
            let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            process.arguments = ["swiftc", "-typecheck", "-I", modules.path, source.path]
            let pipe = Pipe(); process.standardError = pipe; process.standardOutput = pipe
            try process.run(); process.waitUntilExit()
            return (process.terminationStatus, String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
        }
        let control = try typecheck("import TelunTlsAuth\nlet _ = TlsAuthLimits()\nfunc f(_ c: SecureChannel) -> ApplicationRouter { ApplicationRouter(channel: c) }\n")
        try XCTSkipIf(control.status != 0, "the control program does not compile in this environment, so the negative check would prove nothing: \(control.output)")
        // Referring to the initializer without arguments cannot fail for a type reason: the only possible error is the access level.
        let attempt = try typecheck("import TelunTlsAuth\nlet _ = SecureChannel.init\n")
        XCTAssertNotEqual(attempt.status, 0, "an outsider must not be able to construct a SecureChannel")
        XCTAssertTrue(attempt.output.contains("inaccessible") || attempt.output.contains("protection level"), "it must fail because of the access level, not for another reason: \(attempt.output)")
        let subclass = try typecheck("import TelunTlsAuth\nfinal class Evil: SecureChannel {}\n")
        XCTAssertNotEqual(subclass.status, 0, "an outsider must not subclass SecureChannel")
        XCTAssertTrue(subclass.output.contains("final"), "it must fail because SecureChannel is final: \(subclass.output)")
    }
}
