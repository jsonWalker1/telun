import CryptoKit
import Foundation
import Security
import XCTest
@testable import TelunTlsTransport

/// Real Security.framework on the Mac that runs these tests: nothing here is a mock of the operating system, except the explicitly named failure injections.
@available(macOS 15.0, *)
final class TlsLeafIdentityTests: XCTestCase {
    private func commonName(of der: Data) -> String? {
        guard let cert = SecCertificateCreateWithData(nil, der as CFData) else { return nil }
        return SecCertificateCopySubjectSummary(cert) as String?
    }
    private func keychainCounts() throws -> [String: Int] {
        var counts: [String: Int] = [:]
        for (name, cls) in [("key", kSecClassKey), ("certificate", kSecClassCertificate), ("identity", kSecClassIdentity), ("password", kSecClassGenericPassword)] {
            for dataProtection in [false, true] {
                var query: [String: Any] = [kSecClass as String: cls, kSecMatchLimit as String: kSecMatchLimitAll, kSecReturnAttributes as String: true]
                if dataProtection { query[kSecUseDataProtectionKeychain as String] = true }
                var result: CFTypeRef?
                let status = SecItemCopyMatching(query as CFDictionary, &result)
                switch status {
                case errSecSuccess: counts["\(name)/\(dataProtection ? "dp" : "legacy")"] = (result as? [[String: Any]])?.count ?? 0
                case errSecItemNotFound: counts["\(name)/\(dataProtection ? "dp" : "legacy")"] = 0
                default: throw XCTSkip("the keychain could not be listed without interaction (status \(status)): the no-persistence count test needs a readable keychain")
                }
            }
        }
        return counts
    }

    // MARK: a usable in-memory identity

    func testCreatesAnImportedIdentityWhoseCertificateIsTheOneReported() throws {
        let leaf = try TlsLeafIdentityFactory.make()
        var certificate: SecCertificate?
        XCTAssertEqual(SecIdentityCopyCertificate(leaf.secIdentity, &certificate), errSecSuccess)
        XCTAssertEqual(SecCertificateCopyData(try XCTUnwrap(certificate)) as Data, leaf.certificateDER)
        XCTAssertFalse(leaf.isHardwareBacked, "a throw-away TLS key is software; it must never be presented as a hardware-backed device identity")
    }

    func testCertificatePublicKeyIsTheKeyOfTheImportedPrivateKey() throws {
        let leaf = try TlsLeafIdentityFactory.make()
        var privateKey: SecKey?
        XCTAssertEqual(SecIdentityCopyPrivateKey(leaf.secIdentity, &privateKey), errSecSuccess)
        let certificate = try XCTUnwrap(SecCertificateCreateWithData(nil, leaf.certificateDER as CFData))
        let publicKey = try XCTUnwrap(SecCertificateCopyKey(certificate))
        let exported = try XCTUnwrap(SecKeyCopyExternalRepresentation(publicKey, nil) as Data?)
        XCTAssertEqual(exported, leaf.publicKey, "the reported public key is the certificate's key (X9.63)")
        // The private key signs, the certificate's key verifies: they are a pair, proved by an actual signature.
        let message = Data("leaf-pair-check".utf8)
        var error: Unmanaged<CFError>?
        let signature = try XCTUnwrap(SecKeyCreateSignature(try XCTUnwrap(privateKey), .ecdsaSignatureMessageX962SHA256, message as CFData, &error) as Data?)
        XCTAssertTrue(SecKeyVerifySignature(publicKey, .ecdsaSignatureMessageX962SHA256, message as CFData, signature as CFData, &error))
        XCTAssertTrue(try P256.Signing.PublicKey(x963Representation: leaf.publicKey).isValidSignature(P256.Signing.ECDSASignature(derRepresentation: signature), for: message))
    }

    func testCertificateIsP256SelfSignedWithTheDocumentedFields() throws {
        let leaf = try TlsLeafIdentityFactory.make(now: Date(timeIntervalSince1970: 1_800_000_000), validity: 30 * 86400)
        let certificate = try XCTUnwrap(SecCertificateCreateWithData(nil, leaf.certificateDER as CFData))
        let key = try XCTUnwrap(SecCertificateCopyKey(certificate))
        let attributes = try XCTUnwrap(SecKeyCopyAttributes(key) as? [String: Any])
        XCTAssertEqual(attributes[kSecAttrKeyType as String] as? String, kSecAttrKeyTypeECSECPrimeRandom as String)
        XCTAssertEqual(attributes[kSecAttrKeySizeInBits as String] as? Int, 256)
        XCTAssertEqual(leaf.publicKey.count, 65); XCTAssertEqual(leaf.publicKey.first, 0x04)
        XCTAssertTrue(try XCTUnwrap(commonName(of: leaf.certificateDER)).hasPrefix("telun-tls-"))
        XCTAssertEqual(leaf.notBefore, Date(timeIntervalSince1970: 1_800_000_000 - 86400))
        XCTAssertEqual(leaf.notAfter, Date(timeIntervalSince1970: 1_800_000_000 + 30 * 86400))
    }

    func testAnIndependentParserAgreesAboutCurveSignatureAlgorithmAndValidity() throws {
        let openssl = "/usr/bin/openssl"
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: openssl), "no openssl on this Mac: the independent check was not run")
        let leaf = try TlsLeafIdentityFactory.make(now: Date(timeIntervalSince1970: 1_800_000_000), validity: 30 * 86400)
        let process = Process(); process.executableURL = URL(fileURLWithPath: openssl); process.arguments = ["x509", "-inform", "DER", "-noout", "-text"]
        let input = Pipe(), output = Pipe(); process.standardInput = input; process.standardOutput = output; process.standardError = output
        try process.run(); input.fileHandleForWriting.write(leaf.certificateDER); input.fileHandleForWriting.closeFile(); process.waitUntilExit()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertTrue(text.contains("ecdsa-with-SHA256"), text)
        XCTAssertTrue(text.contains("prime256v1") || text.contains("P-256"), text)
        XCTAssertTrue(text.contains("CN=telun-tls-") || text.contains("CN = telun-tls-"), text)
        XCTAssertTrue(text.contains("Version: 3") , text)
        XCTAssertFalse(text.contains("X509v3 extensions"), "no extensions: the certificate carries no authority")
        XCTAssertTrue(text.contains("Not Before") && text.contains("Not After"), text)
    }

    // MARK: every identity is new

    func testEveryIdentityIsDifferent() throws {
        let leaves = try (0..<6).map { _ in try TlsLeafIdentityFactory.make() }
        XCTAssertEqual(Set(leaves.map(\.publicKey)).count, 6)
        XCTAssertEqual(Set(leaves.map(\.certificateDER)).count, 6)
        XCTAssertEqual(Set(leaves.compactMap { commonName(of: $0.certificateDER) }).count, 6, "random subjects")
    }

    // MARK: separation from the long-term identity and from the keychain

    func testNothingIsWrittenToAnyKeychain() throws {
        let before = try keychainCounts()
        let leaves = try (0..<3).map { _ in try TlsLeafIdentityFactory.make() }
        let during = try keychainCounts()
        XCTAssertEqual(before, during, "creating and holding leaf identities must not add a key, certificate, identity or password item to any keychain")
        for leaf in leaves {                                   // also: nothing findable by the certificate's own subject
            let query: [String: Any] = [kSecClass as String: kSecClassCertificate, kSecMatchSubjectContains as String: commonName(of: leaf.certificateDER) ?? "x", kSecReturnRef as String: true]
            XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, nil), errSecItemNotFound)
        }
        withExtendedLifetime(leaves) {}
    }

    /// Negative control: the counter above must be able to see a write, otherwise "nothing was written" proves nothing.
    func testTheKeychainCounterDoesDetectAnAddedItem() throws {
        let before = try keychainCounts()
        let service = "dev.bridgey.tls-transport-test-control-\(UUID().uuidString)"
        let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "control", kSecValueData as String: Data([1])]
        let status = SecItemAdd(add as CFDictionary, nil)
        try XCTSkipIf(status != errSecSuccess, "the control item could not be added (status \(status)): the counter's sensitivity was not demonstrated")
        defer { SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary) }
        XCTAssertNotEqual(try keychainCounts(), before, "an added keychain item must change the counts")
    }

    func testTheFactoryHasNoTouchPointWithTheLongTermIdentityOrPersistence() throws {
        let directory = repositoryFile("platform/macos/tls-transport/Sources/TelunTlsTransport")
        let forbidden = ["SecureEnclave", "MacIdentity", "TelunIdentityKey", "SecItemAdd", "SecItemUpdate", "SecIdentityCreate", "kSecAttrTokenID", "kSecAttrIsPermanent", "UserDefaults", "NSLog(", "print(", "os_log", "Logger("]
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for word in forbidden { XCTAssertFalse(text.contains(word), "\(file.lastPathComponent) must not use \(word)") }
        }
        // The only factory entry point takes no identity, signer or key argument.
        let factory = try String(contentsOf: directory.appendingPathComponent("TlsLeafIdentity.swift"), encoding: .utf8)
        XCTAssertTrue(factory.contains("static func make(now: Date = Date(), validity: TimeInterval"))
    }

    func testDescriptionsDoNotExposeKeyMaterial() throws {
        let known = P256.Signing.PrivateKey()
        var deps = TlsLeafIdentityFactory.Dependencies.system; deps.generateKey = { known }
        let leaf = try TlsLeafIdentityFactory.make(dependencies: deps)
        let text = "\(leaf) \(String(reflecting: leaf)) \(dump(leaf))"
        for secret in [known.rawRepresentation, known.derRepresentation] {
            XCTAssertFalse(text.contains(secret.map { String(format: "%02x", $0) }.joined()), "no private key bytes in any description")
            XCTAssertFalse(text.contains(secret.base64EncodedString()), "no private key bytes in any description")
        }
    }

    // MARK: failures (explicit injections around the real code)

    func testKeyGenerationFailureIsReported() {
        var deps = TlsLeafIdentityFactory.Dependencies.system; deps.generateKey = { throw NSError(domain: "test", code: 1) }
        XCTAssertThrowsError(try TlsLeafIdentityFactory.make(dependencies: deps)) { XCTAssertEqual($0 as? TlsLeafIdentityError, .keyGenerationFailed) }
    }

    func testSigningFailureIsReported() {
        var deps = TlsLeafIdentityFactory.Dependencies.system; deps.signTBS = { _, _ in throw NSError(domain: "test", code: 2) }
        XCTAssertThrowsError(try TlsLeafIdentityFactory.make(dependencies: deps)) { XCTAssertEqual($0 as? TlsLeafIdentityError, .certificateSigningFailed) }
    }

    func testAnImportFailureCarriesTheStatusAndLeavesNothingBehind() throws {
        let before = try keychainCounts()
        var deps = TlsLeafIdentityFactory.Dependencies.system; deps.importPKCS12 = { _, _ in (errSecAuthFailed, nil) }
        XCTAssertThrowsError(try TlsLeafIdentityFactory.make(dependencies: deps)) { XCTAssertEqual($0 as? TlsLeafIdentityError, .pkcs12ImportFailed(errSecAuthFailed)) }
        XCTAssertEqual(try keychainCounts(), before)
    }

    func testWithoutMemoryOnlyImportTheIdentityIsRefusedBeforeAnyKeyExistsAndNothingIsWritten() throws {
        // macOS before 15 has no kSecImportToMemoryOnly: importing there would add the key to the default keychain, so the factory must refuse, not fall back.
        let before = try keychainCounts()
        var generated = 0
        var deps = TlsLeafIdentityFactory.Dependencies.system; deps.memoryOnlyImportAvailable = false
        deps.generateKey = { generated += 1; return P256.Signing.PrivateKey() }
        XCTAssertThrowsError(try TlsLeafIdentityFactory.make(dependencies: deps)) { XCTAssertEqual($0 as? TlsLeafIdentityError, .memoryOnlyImportUnavailable) }
        XCTAssertEqual(generated, 0, "no key was generated")
        XCTAssertEqual(try keychainCounts(), before)
    }

    func testThisMacSupportsMemoryOnlyImport() {
        XCTAssertTrue(TlsLeafIdentityFactory.Dependencies.system.memoryOnlyImportAvailable, "the tests that import a PKCS#12 need macOS 15 or later (observed: macOS 27.0.1)")
    }

    func testAnImportWithoutAnIdentityIsReported() {
        var deps = TlsLeafIdentityFactory.Dependencies.system; deps.importPKCS12 = { _, _ in (errSecSuccess, []) }
        XCTAssertThrowsError(try TlsLeafIdentityFactory.make(dependencies: deps)) { XCTAssertEqual($0 as? TlsLeafIdentityError, .noIdentityInImport) }
    }

    func testARejectedCertificateIsReported() {
        var deps = TlsLeafIdentityFactory.Dependencies.system; deps.createCertificate = { _ in nil }
        XCTAssertThrowsError(try TlsLeafIdentityFactory.make(dependencies: deps)) { XCTAssertEqual($0 as? TlsLeafIdentityError, .certificateRejected) }
    }

    func testThePKCS12PasswordIsReallyRequiredAndIsRandomPerIdentity() throws {
        var captured: [(Data, String)] = []
        var deps = TlsLeafIdentityFactory.Dependencies.system
        let realImport = deps.importPKCS12
        deps.importPKCS12 = { data, password in captured.append((data, password)); return realImport(data, password) }
        _ = try TlsLeafIdentityFactory.make(dependencies: deps); _ = try TlsLeafIdentityFactory.make(dependencies: deps)
        XCTAssertNotEqual(captured[0].1, captured[1].1, "a fresh random password per identity")
        XCTAssertGreaterThanOrEqual(captured[0].1.count, 20)
        let (status, items) = TlsLeafIdentityFactory.Dependencies.system.importPKCS12(captured[0].0, "not the password")
        XCTAssertNotEqual(status, errSecSuccess, "the password protects the container: a wrong one must not import")
        XCTAssertTrue(items == nil || items!.isEmpty)
    }
}

/// Locates a file of the repository from this source file.
func repositoryFile(_ relative: String, file: String = #filePath) -> URL {
    var url = URL(fileURLWithPath: file)
    while url.path != "/" {
        url.deleteLastPathComponent()
        let candidate = url.appendingPathComponent(relative)
        if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
    }
    fatalError("repository file not found: \(relative)")
}
