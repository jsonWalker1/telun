import CryptoKit
import Foundation
import LocalAuthentication
import Security
import XCTest
@testable import BridgeyMac

/// Non-interactive signing for tls.auth (docs/architecture/security/tls13/interfaces.md section 3.1).
/// Evidence labels in this file: tests named "...Real..." use the real Secure Enclave of the Mac running them and are skipped without one;
/// tests named "...Simulated..." build the error OBJECTS the operating system was observed to return (domain and code from the lab runs)
/// and prove the classification only, never the behaviour of the operating system.
final class MacIdentityNonInteractiveTests: XCTestCase {
    private final class ScriptedKeychain {
        var results: [String: (OSStatus, Data?)]
        private(set) var added: [(account: String, data: Data)] = []
        private(set) var deleted: [String] = []
        init(_ results: [String: (OSStatus, Data?)] = [:]) { self.results = results }
        var access: MacIdentity.KeychainAccess {
            MacIdentity.KeychainAccess(
                copy: { account in self.results[account] ?? (errSecItemNotFound, nil) },
                add: { account, data in self.added.append((account, data)); self.results[account] = (errSecSuccess, data); return errSecSuccess },
                delete: { account in self.deleted.append(account); return self.results.removeValue(forKey: account) != nil ? errSecSuccess : errSecItemNotFound }
            )
        }
    }
    private static let noEnclave = MacIdentity.EnclaveAccess(isAvailable: { false }, generate: { throw IdentityKeyError.enclaveRefused }, load: { _ in throw IdentityKeyError.enclaveRefused })
    private func requireEnclave() throws { try XCTSkipUnless(SecureEnclaveIdentityKey.isAvailable, "needs a Mac with a Secure Enclave") }
    private let message = Data("bridgey-nonint-test".utf8)

    private func verifies(_ identity: MacIdentity, _ der: Data) throws -> Bool {
        let publicKey = try P256.Signing.PublicKey(x963Representation: XCTUnwrap(Data(base64Encoded: XCTUnwrap(identity.publicKey))))
        return publicKey.isValidSignature(try P256.Signing.ECDSASignature(derRepresentation: der), for: message)
    }

    // MARK: successful non-interactive signing

    func testSoftwareIdentitySignsNonInteractivelyInTheWireFormat() throws {
        let identity = MacIdentity(keychain: ScriptedKeychain().access, enclave: Self.noEnclave)
        guard case .signed(let der) = identity.signNonInteractive(message) else { return XCTFail("expected a signature") }
        XCTAssertTrue(try verifies(identity, der), "DER ECDSA-SHA256 over the same public key, as MacIdentity.sign")
    }

    func testRealSecureEnclaveIdentitySignsNonInteractivelyAndKeepsItsStorage() throws {
        try requireEnclave()
        let keychain = ScriptedKeychain()
        let identity = MacIdentity(keychain: keychain.access)
        XCTAssertEqual(identity.protection, .secureEnclave)
        let storedBefore = keychain.results.mapValues { $0.1 }
        guard case .signed(let der) = identity.signNonInteractive(message) else { return XCTFail("expected a signature from the Secure Enclave") }
        XCTAssertTrue(try verifies(identity, der))
        XCTAssertEqual(identity.protection, .secureEnclave, "no fallback to a software key")
        XCTAssertEqual(keychain.added.map(\.account), [MacIdentity.enclaveAccount], "signing stores nothing and creates no software item")
        XCTAssertTrue(keychain.deleted.isEmpty)
        XCTAssertEqual(keychain.results.mapValues { $0.1 }, storedBefore, "the stored Secure Enclave reference is untouched")
        XCTAssertNil(keychain.results[MacIdentity.defaultAccount], "no software identity appeared")
    }

    func testRealSecureEnclaveIdentityKeepsItsPublicKeyAcrossARestart() throws {
        try requireEnclave()
        let keychain = ScriptedKeychain()
        let first = MacIdentity(keychain: keychain.access)
        let second = MacIdentity(keychain: keychain.access, firstInstall: false)      // the app starts again over the same Keychain
        XCTAssertEqual(first.publicKey, second.publicKey, "the identity survives a restart, so every pin stays valid")
        XCTAssertEqual(keychain.added.count, 1, "the restart created no key")
        guard case .signed(let der) = second.signNonInteractive(message) else { return XCTFail() }
        XCTAssertTrue(try verifies(first, der), "the restarted identity signs for the same public key")
    }

    // MARK: user interaction

    /// Real Secure Enclave: a key that REQUIRES the user, used with a non-interactive request. Observed on macOS 27.0.1: LocalAuthentication -1004 at once, no prompt.
    func testRealSecureEnclaveKeyThatNeedsTheUserIsRefusedWithoutAPrompt() throws {
        try requireEnclave()
        var error: Unmanaged<CFError>?
        let access = try XCTUnwrap(SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], &error))
        let key = try SecureEnclave.P256.Signing.PrivateKey(compactRepresentable: false, accessControl: access)    // not persisted anywhere
        let started = Date()
        XCTAssertThrowsError(try SecureEnclaveIdentityKey.signNonInteractively(key: key, data: message)) { thrown in
            XCTAssertEqual((thrown as NSError).domain, "com.apple.LocalAuthentication")
            XCTAssertEqual((thrown as NSError).code, LAError.notInteractive.rawValue)
            XCTAssertEqual(IdentitySigningError.classify(thrown), .userInteractionRequired)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 3, "a non-interactive request must fail at once, never wait for the user")
    }

    func testRealSecureEnclaveIdentityPolicyKeyIsNotAffectedByTheNonInteractiveContext() throws {
        try requireEnclave()
        let key = try SecureEnclaveIdentityKey.generate()
        let der = try key.signatureNonInteractive(for: message)
        XCTAssertTrue(try P256.Signing.PublicKey(x963Representation: key.publicKey).isValidSignature(P256.Signing.ECDSASignature(derRepresentation: der), for: message))
    }

    // MARK: classification (simulated error objects)

    func testSimulatedErrorObjectsAreClassified() {
        func ns(_ domain: String, _ code: Int) -> NSError { NSError(domain: domain, code: code) }
        // Shapes observed in the lab (debug/cases/2026-12-mac-key-auth-lab, 2026-12-nonint-sign).
        XCTAssertEqual(IdentitySigningError.classify(ns("com.apple.LocalAuthentication", -1004)), .userInteractionRequired)
        XCTAssertEqual(IdentitySigningError.classify(ns(NSOSStatusErrorDomain, -25308)), .temporarilyUnavailable(.keyStoreLocked), "a locked key store is temporary, not a request for the user")
        // Mapped by documentation or by policy, NOT observed.
        XCTAssertEqual(IdentitySigningError.classify(ns("com.apple.LocalAuthentication", -2)), .userInteractionRequired)
        XCTAssertEqual(IdentitySigningError.classify(IdentityKeyError.malformed), .permanentFailure(.keyInvalidated))
        XCTAssertEqual(IdentitySigningError.classify(IdentityKeyError.enclaveRefused), .temporarilyUnavailable(.hardwareBusy))
        XCTAssertEqual(IdentitySigningError.classify(CryptoKitError.incorrectKeySize), .permanentFailure(.signatureError))
        XCTAssertEqual(IdentitySigningError.classify(ns("SomeUnknownDomain", 42)), .temporarilyUnavailable(.hardwareBusy), "an unknown error is temporary and therefore bounded by the planner's key-failure cap")
    }

    // MARK: key state without a usable key

    func testAnUnavailableKeychainIsTemporaryAndChangesNothing() {
        let keychain = ScriptedKeychain([MacIdentity.defaultAccount: (errSecInteractionNotAllowed, nil)])
        let identity = MacIdentity(keychain: keychain.access, enclave: Self.noEnclave)
        XCTAssertEqual(identity.signNonInteractive(message), .temporarilyUnavailable(.notYetAvailable))
        XCTAssertTrue(keychain.added.isEmpty); XCTAssertTrue(keychain.deleted.isEmpty)
    }

    func testALostIdentityIsPermanentAndNoKeyIsCreatedBySigning() {
        let keychain = ScriptedKeychain()
        let identity = MacIdentity(keychain: keychain.access, enclave: Self.noEnclave, firstInstall: false)
        XCTAssertEqual(identity.status, .lost)
        XCTAssertEqual(identity.signNonInteractive(message), .permanentFailure(.keyMissing))
        XCTAssertTrue(keychain.added.isEmpty, "signing never creates an identity")
    }

    func testAnUnreadableOrConflictingIdentityIsPermanent() {
        let unreadable = MacIdentity(keychain: ScriptedKeychain([MacIdentity.defaultAccount: (errSecSuccess, Data([1, 2, 3]))]).access, enclave: Self.noEnclave)
        XCTAssertEqual(unreadable.status, .unreadable)
        XCTAssertEqual(unreadable.signNonInteractive(message), .permanentFailure(.keyInvalidated))
        let software = SoftwareIdentityKey(P256.Signing.PrivateKey()).rawRepresentation
        let conflict = MacIdentity(keychain: ScriptedKeychain([MacIdentity.defaultAccount: (errSecSuccess, software), MacIdentity.enclaveAccount: (errSecSuccess, Data([9]))]).access, enclave: Self.noEnclave)
        XCTAssertEqual(conflict.status, .conflict)
        XCTAssertEqual(conflict.signNonInteractive(message), .permanentFailure(.keyInvalidated))
    }

    func testAnEnclaveThatCannotCreateAKeyNeverFallsBackToSoftwareWhileSigning() {
        let keychain = ScriptedKeychain()
        let failing = MacIdentity.EnclaveAccess(isAvailable: { true }, generate: { throw IdentityKeyError.enclaveRefused }, load: { _ in throw IdentityKeyError.enclaveRefused })
        let identity = MacIdentity(keychain: keychain.access, enclave: failing)
        XCTAssertEqual(identity.signNonInteractive(message), .temporarilyUnavailable(.notYetAvailable))
        XCTAssertTrue(keychain.added.isEmpty, "no software key was stored")
    }

    // MARK: one attempt

    private final class CountingKey: TelunIdentityKey {
        var calls = 0
        let error: Error?
        let real = SoftwareIdentityKey(P256.Signing.PrivateKey())
        init(error: Error?) { self.error = error }
        var publicKey: Data { real.publicKey }
        var protection: IdentityProtection { .software }
        func signature(for data: Data) throws -> Data { calls += 1; return try real.signature(for: data) }
        func signatureNonInteractive(for data: Data) throws -> Data { calls += 1; if let error { throw error }; return try real.signature(for: data) }
    }

    func testTheKeyIsAskedExactlyOncePerRequestEvenWhenItFails() {
        let key = CountingKey(error: NSError(domain: "com.apple.LocalAuthentication", code: -1004))
        XCTAssertEqual(IdentitySigning.sign(message, with: key), .userInteractionRequired)
        XCTAssertEqual(key.calls, 1, "no retry loop")
        let ok = CountingKey(error: nil)
        if case .signed = IdentitySigning.sign(message, with: ok) {} else { XCTFail() }
        XCTAssertEqual(ok.calls, 1)
    }
}
