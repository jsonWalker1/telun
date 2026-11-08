import CryptoKit
import Foundation
import Security
import XCTest
@testable import BridgeyMac

/// R1: the device identity must never silently change because of a Keychain error. Only a
/// confirmed "no identity stored yet" (errSecItemNotFound in both stores) may create a new key.
final class MacIdentityTests: XCTestCase {
    private let legacy = MacIdentity.defaultAccount
    private let enclaveItem = MacIdentity.enclaveAccount

    /// Scripted Keychain: records every call so a test can prove nothing was deleted or replaced.
    private final class ScriptedKeychain {
        var results: [String: (OSStatus, Data?)]
        var addStatus: OSStatus = errSecSuccess
        private(set) var copies = 0
        private(set) var added: [(account: String, data: Data)] = []
        private(set) var deleted: [String] = []

        init(_ results: [String: (OSStatus, Data?)] = [:]) { self.results = results }

        // Strong captures on purpose: the scripted keychain must outlive the identity under test.
        var access: MacIdentity.KeychainAccess {
            MacIdentity.KeychainAccess(
                copy: { account in
                    self.copies += 1
                    return self.results[account] ?? (errSecItemNotFound, nil)
                },
                add: { account, data in
                    self.added.append((account, data))
                    if self.addStatus == errSecSuccess { self.results[account] = (errSecSuccess, data) }
                    return self.addStatus
                },
                delete: { account in
                    self.deleted.append(account)
                    let existed = self.results.removeValue(forKey: account) != nil
                    return existed ? errSecSuccess : errSecItemNotFound
                }
            )
        }
    }

    private static let noEnclave = MacIdentity.EnclaveAccess(
        isAvailable: { false },
        generate: { throw IdentityKeyError.enclaveRefused },
        load: { _ in throw IdentityKeyError.enclaveRefused }
    )

    private func requireEnclave() throws {
        try XCTSkipUnless(SecureEnclaveIdentityKey.isAvailable, "needs a Mac with a Secure Enclave")
    }

    private func verifies(_ identity: MacIdentity, _ data: Data) throws -> Bool {
        let publicKey = try P256.Signing.PublicKey(x963Representation: XCTUnwrap(Data(base64Encoded: XCTUnwrap(identity.publicKey))))
        let der = try P256.Signing.ECDSASignature(derRepresentation: XCTUnwrap(Data(base64Encoded: XCTUnwrap(identity.sign(data)))))
        return publicKey.isValidSignature(der, for: data)
    }

    // MARK: - Existing software identities (unchanged behaviour)

    func testExistingSoftwareIdentityIsLoadedAndKept() {
        let stored = P256.Signing.PrivateKey()
        let keychain = ScriptedKeychain([legacy: (errSecSuccess, stored.rawRepresentation)])
        let identity = MacIdentity(keychain: keychain.access)
        XCTAssertEqual(identity.status, .available)
        XCTAssertEqual(identity.publicKey, stored.publicKey.x963Representation.base64EncodedString())
        XCTAssertEqual(identity.protection, .software)
        XCTAssertEqual(identity.protection?.hardwareBacked, false, "a software key never reports hardware")
        XCTAssertTrue(keychain.added.isEmpty, "an existing identity is never rotated to a Secure Enclave key")
    }

    func testTransientKeychainErrorNeverReplacesTheIdentity() {
        for status in [errSecInteractionNotAllowed, errSecAuthFailed, errSecNotAvailable, errSecIO, errSecParam] {
            for account in [legacy, enclaveItem] {
                let keychain = ScriptedKeychain([account: (status, nil)])
                let identity = MacIdentity(keychain: keychain.access)
                XCTAssertEqual(identity.status, .unavailable(status), "status \(status) on \(account)")
                XCTAssertTrue(keychain.added.isEmpty, "status \(status) on \(account) must not create a key")
                XCTAssertNil(identity.publicKey, "no identity is presented while unavailable")
                XCTAssertNil(identity.sign(Data("transcript".utf8)), "nothing is signed while unavailable")
                XCTAssertNil(identity.protection)
            }
        }
    }

    func testUnreadableStoredKeyIsNotReplaced() {
        let keychain = ScriptedKeychain([legacy: (errSecSuccess, Data("not a key".utf8))])
        let identity = MacIdentity(keychain: keychain.access)
        XCTAssertEqual(identity.status, .unreadable)
        XCTAssertTrue(keychain.added.isEmpty, "a present but unreadable key is never overwritten")
        XCTAssertNil(identity.publicKey)
    }

    func testFailedFirstSaveIsUnavailableNotAnUnsavedIdentity() {
        let keychain = ScriptedKeychain()
        keychain.addStatus = errSecInteractionNotAllowed
        let identity = MacIdentity(keychain: keychain.access)
        XCTAssertEqual(identity.status, .unavailable(errSecInteractionNotAllowed))
        XCTAssertNil(identity.publicKey, "an identity that could not be persisted is never used")
    }

    func testReloadRecoversTheSameStoredIdentityAfterATransientError() {
        let stored = P256.Signing.PrivateKey()
        let keychain = ScriptedKeychain([legacy: (errSecInteractionNotAllowed, nil)])
        let identity = MacIdentity(keychain: keychain.access)
        XCTAssertFalse(identity.isAvailable)

        keychain.results[legacy] = (errSecSuccess, stored.rawRepresentation) // Keychain unlocked
        XCTAssertTrue(identity.reloadIfUnavailable())
        XCTAssertEqual(identity.publicKey, stored.publicKey.x963Representation.base64EncodedString())
        XCTAssertTrue(keychain.added.isEmpty)

        let copiesBefore = keychain.copies
        XCTAssertTrue(identity.reloadIfUnavailable(), "an available identity is not reloaded")
        XCTAssertEqual(keychain.copies, copiesBefore)
    }

    // MARK: - No silent fallback

    func testMacWithoutSecureEnclaveCreatesAnExplicitSoftwareIdentity() throws {
        let keychain = ScriptedKeychain()
        let identity = MacIdentity(keychain: keychain.access, enclave: Self.noEnclave)
        XCTAssertEqual(identity.protection, .software)
        XCTAssertEqual(keychain.added.map(\.account), [legacy])
        XCTAssertTrue(try verifies(identity, Data("bridgey-auth-v1".utf8)))
    }

    func testEnclaveFailureNeverFallsBackToSoftware() {
        let keychain = ScriptedKeychain()
        let failing = MacIdentity.EnclaveAccess(isAvailable: { true }, generate: { throw IdentityKeyError.enclaveRefused },
                                                load: { _ in throw IdentityKeyError.enclaveRefused })
        let identity = MacIdentity(keychain: keychain.access, enclave: failing)
        XCTAssertFalse(identity.isAvailable)
        XCTAssertTrue(keychain.added.isEmpty, "a Mac with a Secure Enclave never silently creates a software key")
        XCTAssertNil(identity.publicKey)
    }

    func testEnclaveRefusingTheStoredReferenceKeepsItForALaterRetry() {
        let keychain = ScriptedKeychain([enclaveItem: (errSecSuccess, Data("TSE1...".utf8))])
        let refusing = MacIdentity.EnclaveAccess(isAvailable: { true }, generate: { throw IdentityKeyError.enclaveRefused },
                                                 load: { _ in throw IdentityKeyError.enclaveRefused })
        let identity = MacIdentity(keychain: keychain.access, enclave: refusing)
        XCTAssertEqual(identity.status, .unavailable(errSecNotAvailable))
        XCTAssertTrue(keychain.added.isEmpty)
    }

    // MARK: - Secure Enclave identities (this Mac's hardware)

    func testFirstIdentityIsCreatedInTheSecureEnclave() throws {
        try requireEnclave()
        let keychain = ScriptedKeychain()
        let identity = MacIdentity(keychain: keychain.access)
        XCTAssertEqual(identity.status, .available)
        XCTAssertEqual(identity.protection, .secureEnclave)
        XCTAssertEqual(identity.protection?.hardwareBacked, true)
        XCTAssertEqual(keychain.added.map(\.account), [enclaveItem], "only the enclave reference is stored")
        XCTAssertTrue(try verifies(identity, Data("bridgey-auth-v1\u{0}transcript".utf8)))
    }

    func testEnclaveIdentityKeepsTheWireRepresentation() throws {
        try requireEnclave()
        let identity = MacIdentity(keychain: ScriptedKeychain().access)
        let publicKey = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(identity.publicKey)))
        XCTAssertEqual(publicKey.count, 65, "X9.63 uncompressed, as today")
        XCTAssertEqual(publicKey.first, 0x04)
        let signature = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(identity.sign(Data("x".utf8)))))
        XCTAssertNoThrow(try P256.Signing.ECDSASignature(derRepresentation: signature), "DER, as today")
        // The same bytes the Android peer verifies (SHA256withECDSA over X9.63) - see ProtocolCrypto.
    }

    func testEnclaveIdentityIsStableAcrossReloadAndRejectsWrongData() throws {
        try requireEnclave()
        let keychain = ScriptedKeychain()
        let first = MacIdentity(keychain: keychain.access)
        let second = MacIdentity(keychain: keychain.access)
        XCTAssertEqual(second.protection, .secureEnclave)
        XCTAssertEqual(second.publicKey, first.publicKey)
        XCTAssertEqual(keychain.added.count, 1, "the reload did not create a second key")

        let data = Data("bridgey-auth-v1".utf8)
        let publicKey = try P256.Signing.PublicKey(x963Representation: XCTUnwrap(Data(base64Encoded: XCTUnwrap(first.publicKey))))
        let signature = try P256.Signing.ECDSASignature(derRepresentation: XCTUnwrap(Data(base64Encoded: XCTUnwrap(second.sign(data)))))
        XCTAssertTrue(publicKey.isValidSignature(signature, for: data), "a reloaded key signs for the published key")
        XCTAssertFalse(publicKey.isValidSignature(signature, for: Data("bridgey-auth-v2".utf8)))
    }

    func testEnclavePrivateKeyIsNotInTheStoredItem() throws {
        try requireEnclave()
        let key = try SecureEnclaveIdentityKey.generate()
        let stored = key.storedRepresentation
        // No software key can be built from what the app stores: neither the whole item nor any
        // 32-byte window of it signs for the published key.
        let verifier = try P256.Signing.PublicKey(x963Representation: key.publicKey)
        let probe = Data("probe".utf8)
        for offset in 0...(stored.count - 32) {
            guard let candidate = try? P256.Signing.PrivateKey(rawRepresentation: stored.subdata(in: offset..<(offset + 32))) else { continue }
            XCTAssertFalse(verifier.isValidSignature(try candidate.signature(for: probe), for: probe), "offset \(offset)")
        }
        XCTAssertNil(try? P256.Signing.PrivateKey(rawRepresentation: stored))
    }

    func testCorruptedEnclaveReferenceIsUnreadableNotACrashOrANewKey() throws {
        try requireEnclave()
        let stored = try SecureEnclaveIdentityKey.generate().storedRepresentation
        // Every single-bit flip, including the bytes on which CryptoKit itself traps.
        for offset in stride(from: 0, to: stored.count, by: 1) {
            var corrupted = stored
            corrupted[offset] ^= 0x01
            let keychain = ScriptedKeychain([enclaveItem: (errSecSuccess, corrupted)])
            let identity = MacIdentity(keychain: keychain.access)
            XCTAssertFalse(identity.isAvailable, "offset \(offset)")
            XCTAssertTrue(keychain.added.isEmpty, "offset \(offset): a corrupted reference is never replaced")
        }
        for junk in [Data(), Data("TSE1".utf8), Data(repeating: 0, count: 400)] {
            XCTAssertEqual(MacIdentity(keychain: ScriptedKeychain([enclaveItem: (errSecSuccess, junk)]).access).status, .unreadable)
        }
        // A well-formed item whose public key is not the enclave key's: permanent, not "will retry".
        let other = try SecureEnclaveIdentityKey.generate().publicKey
        let start = SecureEnclaveIdentityKey.magic.count + 32
        var mismatched = stored
        mismatched.replaceSubrange(start..<(start + 65), with: other)
        XCTAssertThrowsError(try SecureEnclaveIdentityKey(storedRepresentation: mismatched)) {
            XCTAssertEqual($0 as? IdentityKeyError, .malformed)
        }
        let keychain = ScriptedKeychain([enclaveItem: (errSecSuccess, mismatched)])
        XCTAssertEqual(MacIdentity(keychain: keychain.access).status, .unreadable)
        XCTAssertTrue(keychain.added.isEmpty)
    }

    func testSoftwareAndEnclaveKeyTogetherIsAConflictNotAChoice() throws {
        try requireEnclave()
        let software = P256.Signing.PrivateKey()
        let enclave = try SecureEnclaveIdentityKey.generate()
        let keychain = ScriptedKeychain([legacy: (errSecSuccess, software.rawRepresentation),
                                         enclaveItem: (errSecSuccess, enclave.storedRepresentation)])
        let identity = MacIdentity(keychain: keychain.access)
        XCTAssertEqual(identity.status, .conflict)
        XCTAssertNil(identity.publicKey, "peers may pin either key: neither is presented")
        XCTAssertNil(identity.sign(Data("x".utf8)))
        XCTAssertTrue(keychain.added.isEmpty)
    }

    func testUnreadableEnclaveSlotNextToASoftwareKeyIsRetriedNotIgnored() {
        let software = P256.Signing.PrivateKey()
        let keychain = ScriptedKeychain([legacy: (errSecSuccess, software.rawRepresentation),
                                         enclaveItem: (errSecInteractionNotAllowed, nil)])
        XCTAssertEqual(MacIdentity(keychain: keychain.access).status, .unavailable(errSecInteractionNotAllowed))
    }

    // MARK: - Real Keychain (test-only service)

    func testRealKeychainIdentityIsStableAcrossLoads() {
        let service = "dev.bridgey.tests.identity.\(UUID().uuidString)"
        let first = MacIdentity(service: service)
        defer { MacIdentity.deleteForTesting(service: service) }
        XCTAssertTrue(first.isAvailable)
        XCTAssertEqual(first.protection, SecureEnclaveIdentityKey.isAvailable ? .secureEnclave : .software)
        let second = MacIdentity(service: service)
        XCTAssertEqual(second.publicKey, first.publicKey)
        XCTAssertEqual(second.protection, first.protection)
    }

    func testRealKeychainKeepsAnExistingSoftwareIdentity() {
        let service = "dev.bridgey.tests.identity.\(UUID().uuidString)"
        defer { MacIdentity.deleteForTesting(service: service) }
        let existing = P256.Signing.PrivateKey()
        XCTAssertEqual(MacIdentity.storeSoftwareKeyForTesting(existing, service: service), errSecSuccess)
        let identity = MacIdentity(service: service)
        XCTAssertEqual(identity.publicKey, existing.publicKey.x963Representation.base64EncodedString())
        XCTAssertEqual(identity.protection, .software)
    }

    func testRealKeychainDeletedIdentityIsAFirstLaunch() {
        // Deleting the Keychain item loses the identity for good (peers see a new key and must re-pair):
        // the reference is useless without the item, exactly as the software key was.
        let service = "dev.bridgey.tests.identity.\(UUID().uuidString)"
        defer { MacIdentity.deleteForTesting(service: service) }
        let first = MacIdentity(service: service)
        MacIdentity.deleteForTesting(service: service)
        let second = MacIdentity(service: service)
        XCTAssertTrue(second.isAvailable)
        XCTAssertNotEqual(second.publicKey, first.publicKey)
    }

    // MARK: - Lost identity and Reset Identity (local recovery only)

    func testAnExistingMacWithNoStoredKeyIsALostIdentityNotAFirstLaunch() {
        let keychain = ScriptedKeychain()
        let identity = MacIdentity(keychain: keychain.access, enclave: Self.noEnclave, firstInstall: false)
        XCTAssertEqual(identity.status, .lost)
        XCTAssertEqual(identity.recoveryReason, .lost)
        XCTAssertNil(identity.publicKey, "nothing is presented")
        XCTAssertTrue(keychain.added.isEmpty, "no key is created silently under the old deviceId")
        XCTAssertFalse(identity.reloadIfUnavailable(), "a reload does not create one either")
        XCTAssertTrue(keychain.added.isEmpty)
    }

    func testAFirstInstallStillCreatesItsIdentity() {
        let keychain = ScriptedKeychain()
        let identity = MacIdentity(keychain: keychain.access, enclave: Self.noEnclave, firstInstall: true)
        XCTAssertEqual(identity.status, .available)
        XCTAssertNil(identity.recoveryReason)
    }

    func testOnlyARecoveryStateAllowsReset() {
        let stored = P256.Signing.PrivateKey()
        let keychain = ScriptedKeychain([legacy: (errSecSuccess, stored.rawRepresentation)])
        let identity = MacIdentity(keychain: keychain.access, enclave: Self.noEnclave, firstInstall: false)
        XCTAssertNil(identity.recoveryReason)
        XCTAssertFalse(identity.resetForRecovery(), "a working identity is never reset")
        XCTAssertTrue(keychain.deleted.isEmpty)
        XCTAssertEqual(identity.publicKey, stored.publicKey.x963Representation.base64EncodedString())
        // A Keychain error is temporary, not a lost key.
        let locked = MacIdentity(keychain: ScriptedKeychain([legacy: (errSecInteractionNotAllowed, nil)]).access,
                                 enclave: Self.noEnclave, firstInstall: false)
        XCTAssertNil(locked.recoveryReason)
        XCTAssertFalse(locked.resetForRecovery())
    }

    func testResetAfterALostKeyCreatesANewIdentity() throws {
        let keychain = ScriptedKeychain()
        let identity = MacIdentity(keychain: keychain.access, enclave: Self.noEnclave, firstInstall: false)
        XCTAssertTrue(identity.resetForRecovery())
        XCTAssertEqual(identity.status, .available)
        XCTAssertEqual(identity.protection, .software)
        XCTAssertTrue(try verifies(identity, Data("transcript".utf8)))
        XCTAssertEqual(keychain.added.map(\.account), [legacy])
    }

    func testResetReplacesAnUnreadableOrConflictingKeyOnlyWhenAsked() throws {
        let unreadable = ScriptedKeychain([legacy: (errSecSuccess, Data([1, 2, 3]))])
        let identity = MacIdentity(keychain: unreadable.access, enclave: Self.noEnclave, firstInstall: false)
        XCTAssertEqual(identity.recoveryReason, .unreadable)
        XCTAssertTrue(unreadable.deleted.isEmpty, "never removed without the user's reset")
        XCTAssertTrue(identity.resetForRecovery())
        XCTAssertEqual(Set(unreadable.deleted), [legacy, enclaveItem])
        XCTAssertEqual(identity.status, .available)
    }

    func testAResetThatCannotRemoveTheOldKeyKeepsTheRecoveryState() {
        let keychain = ScriptedKeychain([legacy: (errSecSuccess, Data([1, 2, 3]))])
        let failing = MacIdentity.KeychainAccess(copy: keychain.access.copy, add: keychain.access.add,
                                                 delete: { _ in errSecInteractionNotAllowed })
        let identity = MacIdentity(keychain: failing, enclave: Self.noEnclave, firstInstall: false)
        XCTAssertFalse(identity.resetForRecovery())
        XCTAssertEqual(identity.recoveryReason, .unreadable)
        XCTAssertTrue(keychain.added.isEmpty)
    }

    func testResetOnASecureEnclaveMacCreatesAnEnclaveIdentity() throws {
        try requireEnclave()
        let keychain = ScriptedKeychain()
        let identity = MacIdentity(keychain: keychain.access, firstInstall: false)
        XCTAssertEqual(identity.recoveryReason, .lost)
        XCTAssertTrue(identity.resetForRecovery())
        XCTAssertEqual(identity.protection, .secureEnclave)
        XCTAssertTrue(try verifies(identity, Data("transcript".utf8)))
    }
}
