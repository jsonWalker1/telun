#if DEBUG   // uses the DEBUG-only test seam of the registry; compiled out of release test runs
import CryptoKit
import Foundation
import TelunTlsAuth
import XCTest
@testable import BridgeyMac

/// C2.1: the TLS auth ports over the real MacTrustRegistry, the real revocation logic and MacIdentity. Each test states the contract it protects; the registry and identity
/// are the production types over fake Keychain boundaries (FakeKeychain, KeychainRevocationTests.swift), not copies of their logic.
final class TlsAdaptersTests: XCTestCase {
    private final class Revocations: RevocationStoring {
        var state: RevocationState
        init(_ state: RevocationState = .empty) { self.state = state }
        func read() -> RevocationState { state }
        func begin(_ id: String) -> Bool {
            guard state != .unreadable else { return false }
            state = .ids(state.pendingIDs.union([id])); return true
        }
        func complete(_ id: String) -> Bool {
            guard state != .unreadable else { return false }
            let rest = state.pendingIDs.filter { !MacTrustRegistry.sameDevice($0, id) }
            state = rest.isEmpty ? .empty : .ids(Set(rest)); return true
        }
    }

    private let service = "dev.bridgey.tests.tlsadapters", account = "trusted-devices-v1"
    private let device = UUID().uuidString.lowercased()
    private let validKey = P256.Signing.PrivateKey().publicKey.x963Representation

    private func registry(keychain: FakeKeychain = FakeKeychain(), revocations: RevocationStoring = Revocations()) -> MacTrustRegistry {
        MacTrustRegistry(service: service, account: account, migrating: [], revocations: revocations, keychain: keychain)
    }

    @discardableResult
    private func pin(_ r: MacTrustRegistry, _ id: String, base64 key: String) -> PinWriteResult {
        r.replacePin(deviceID: id, expected: .absent, identityKey: key, name: "Phone", verifiedPlatform: "android", at: Date())
    }

    // MARK: TlsPinDirectory

    func testAPinnedDeviceYieldsTheExactStoredKeyAndId() {
        let r = registry(); pin(r, device, base64: validKey.base64EncodedString())
        let peer = TlsPinDirectory(trust: r).pinnedPeer(deviceID: device)
        XCTAssertEqual(peer, PinnedPeer(deviceID: device, identityKey: validKey))
    }

    func testAnUnpinnedDeviceHasNoPin() {
        XCTAssertNil(TlsPinDirectory(trust: registry()).pinnedPeer(deviceID: device))
    }

    func testAnotherSpellingOfTheSameUuidIsNotFound() {
        let r = registry(); pin(r, device, base64: validKey.base64EncodedString())
        XCTAssertNil(TlsPinDirectory(trust: r).pinnedPeer(deviceID: device.uppercased()), "the lookup is byte-exact, never by UUID value")
    }

    func testAMalformedStoredKeyIsNeverRepairedOrAccepted() {
        let good = validKey.base64EncodedString()
        let offCurve = Data([4]) + Data(repeating: 1, count: 64)
        let cases: [(String, String)] = [
            ("not base64", "###"),
            ("whitespace around a valid encoding", " \(good)\n"),
            ("missing padding", String(good.dropLast(1))),
            ("empty", ""),
            ("64 bytes", validKey.dropFirst().base64EncodedString()),
            ("66 bytes", (validKey + Data([0])).base64EncodedString()),
            ("compressed point", P256.Signing.PrivateKey().publicKey.compressedRepresentation.base64EncodedString()),
            ("wrong prefix byte", (Data([2]) + validKey.dropFirst()).base64EncodedString()),
            ("65 bytes that are not on the curve", offCurve.base64EncodedString()),
        ]
        for (name, stored) in cases {
            let r = registry(); pin(r, device, base64: stored)
            XCTAssertNil(TlsPinDirectory(trust: r).pinnedPeer(deviceID: device), name)
        }
    }

    func testARegistryThatCannotEstablishTrustExposesNoPin() throws {
        let keychain = FakeKeychain()
        let blob = try JSONEncoder().encode([device: MacTrustedDevice(id: device, name: "Phone", identityKey: validKey.base64EncodedString())])
        keychain.seed(blob, service: service, account: account)
        keychain.readFailure = errSecInteractionNotAllowed
        let r = registry(keychain: keychain)
        XCTAssertEqual(r.lock, .trustUnreadable)
        XCTAssertNil(TlsPinDirectory(trust: r).pinnedPeer(deviceID: device))
    }

    func testADeviceWhoseForgetIsPendingHasNoPinAndNoCachedAnswer() {
        let keychain = FakeKeychain(), revocations = Revocations()
        let r = registry(keychain: keychain, revocations: revocations); pin(r, device, base64: validKey.base64EncodedString())
        let pins = TlsPinDirectory(trust: r)
        XCTAssertNotNil(pins.pinnedPeer(deviceID: device))
        keychain.writeSucceeds = false                       // the Keychain refuses the removal: the Forget stays pending
        XCTAssertEqual(r.forget(deviceID: device), .incomplete)
        XCTAssertNil(pins.pinnedPeer(deviceID: device), "the same adapter instance answers for the state now")
        XCTAssertTrue(TlsRevocationView(trust: r).isRevocationPending(device))
    }

    // MARK: TlsRevocationView

    func testNoRevocationRecordMeansNothingIsPending() {
        XCTAssertFalse(TlsRevocationView(trust: registry(revocations: Revocations(.empty))).isRevocationPending(device))
    }

    func testAPendingEntryBlocksThatDeviceOnlyAndByUuidValue() {
        // The registry finishes pending removals when it loads, so the entry appears after it started (a Forget begun while the app runs).
        let revocations = Revocations(.empty)
        let view = TlsRevocationView(trust: registry(revocations: revocations))
        revocations.state = .ids([device])
        XCTAssertTrue(view.isRevocationPending(device))
        XCTAssertTrue(view.isRevocationPending(device.uppercased()), "recorded by UUID value, like Forget")
        XCTAssertFalse(view.isRevocationPending(UUID().uuidString.lowercased()))
    }

    func testAnUnreadableRecordIsPending() {
        XCTAssertTrue(TlsRevocationView(trust: registry(revocations: Revocations(.unreadable))).isRevocationPending(device))
    }

    func testTheViewIsReadEveryTimeAndNeverCached() {
        let revocations = Revocations(.empty)
        let view = TlsRevocationView(trust: registry(revocations: revocations))
        XCTAssertFalse(view.isRevocationPending(device))
        revocations.state = .ids([device])
        XCTAssertTrue(view.isRevocationPending(device))
        revocations.state = .empty
        XCTAssertFalse(view.isRevocationPending(device))
    }

    // MARK: CR-2: the store that cannot answer is not the same as a store that says no

    func testAMainThreadTimeoutIsUnavailableNotAbsentAndNotPending() {
        let r = registry(); pin(r, device, base64: validKey.base64EncodedString())
        let saved = MainThreadConfinement.readTimeout; MainThreadConfinement.readTimeout = 0.05; defer { MainThreadConfinement.readTimeout = saved }
        let done = DispatchSemaphore(value: 0); var lookup: PinLookup?, status: RevocationStatus?, boolean: Bool?
        Thread.detachNewThread { [device] in
            lookup = TlsPinDirectory(trust: r).lookup(deviceID: device); status = TlsRevocationView(trust: r).status(device)
            boolean = TlsRevocationView(trust: r).isRevocationPending(device); done.signal()
        }
        done.wait()                                                      // the main thread is busy: the hop cannot run in time
        XCTAssertEqual(lookup, .unavailable); XCTAssertEqual(status, .unavailable)
        XCTAssertEqual(boolean, true, "the Boolean form fails closed")
        XCTAssertEqual(TlsPinDirectory(trust: r).lookup(deviceID: device), .pinned(PinnedPeer(deviceID: device, identityKey: validKey)), "on the main thread the store answers")
        XCTAssertEqual(TlsRevocationView(trust: r).status(device), .clear)
    }

    func testAGenuineAbsenceAndAPendingForgetAreNotUnavailable() {
        XCTAssertEqual(TlsPinDirectory(trust: registry()).lookup(deviceID: device), .absent)
        let revocations = Revocations(.empty); let view = TlsRevocationView(trust: registry(revocations: revocations))
        XCTAssertEqual(view.status(device), .clear)
        revocations.state = .ids([device]); XCTAssertEqual(view.status(device), .pending)
        revocations.state = .unreadable; XCTAssertEqual(view.status(device), .pending, "LIMIT: an unreadable Keychain record is still pending")
    }

    func testTheProductionAdaptersDeclareThatTheyReportUnavailability() {
        XCTAssertTrue(TlsPinDirectory(trust: registry()).reportsStoreUnavailability)
        XCTAssertTrue(TlsRevocationView(trust: registry()).reportsStoreUnavailability)
    }

    func testStoreUnavailableIsTransientAndNoPinAndRevokedStayPermanent() {
        XCTAssertEqual(TlsAttemptEnd.of(TlsEnd.storeUnavailable), TlsAttemptEnd(.storeUnavailable, .transient, .transient(.storeUnavailable)))
        XCTAssertEqual(TlsAttemptEnd.of(TlsAuthFailure.transient(.storeUnavailable)).failureClass, .transient)
        XCTAssertEqual(TlsAttemptEnd.of(LocalReason.storeUnavailable), TlsAttemptEnd(.storeUnavailable, .transient, .transient(.storeUnavailable)))
        XCTAssertEqual(TlsAttemptEnd.of(TlsEnd.noPin).failureClass, .permanent); XCTAssertEqual(TlsAttemptEnd.of(TlsEnd.revoked).failureClass, .permanent)
        XCTAssertEqual(TlsAttemptEnd.of(LocalReason.unpinnedDialer).failureClass, .permanent); XCTAssertEqual(TlsAttemptEnd.of(LocalReason.revoked).failureClass, .permanent)
        XCTAssertEqual(TlsAttemptEnd.of(TlsAuthFailure.permanent(.noPin)).failureClass, .permanent)
        XCTAssertEqual(TlsAttemptEnd.of(TlsAuthFailure.permanent(.revocationPending)).failureClass, .permanent)
    }

    // MARK: TlsIdentitySigner

    private final class Scripted {
        var items: [String: (OSStatus, Data?)] = [:]
        var access: MacIdentity.KeychainAccess {
            MacIdentity.KeychainAccess(
                copy: { self.items[$0] ?? (errSecItemNotFound, nil) },
                add: { self.items[$0] = (errSecSuccess, $1); return errSecSuccess },
                delete: { self.items.removeValue(forKey: $0) != nil ? errSecSuccess : errSecItemNotFound })
        }
    }
    private static let noEnclave = MacIdentity.EnclaveAccess(isAvailable: { false }, generate: { throw IdentityKeyError.enclaveRefused }, load: { _ in throw IdentityKeyError.enclaveRefused })
    private let message = Data("tls-auth-context".utf8)

    func testARealIdentitySignsInTheWireFormatForItsOwnPublicKey() throws {
        let identity = MacIdentity(keychain: Scripted().access, enclave: Self.noEnclave)
        let lifecycle = TlsIdentityLifecycle(read: { identity.tlsIdentityRead() }, store: nil)
        let signer = try XCTUnwrap(TlsIdentitySigner(lifecycle: lifecycle, identity: identity))
        XCTAssertEqual(signer.publicKey.base64EncodedString(), identity.publicKey)
        guard case .signed(let der) = signer.sign(message, interaction: .forbidden) else { return XCTFail("expected a signature") }
        let publicKey = try P256.Signing.PublicKey(x963Representation: signer.publicKey)
        XCTAssertTrue(publicKey.isValidSignature(try P256.Signing.ECDSASignature(derRepresentation: der), for: message))
    }

    func testALostIdentityHasNoSigner() {
        let identity = MacIdentity(keychain: Scripted().access, enclave: Self.noEnclave, firstInstall: false)
        XCTAssertEqual(identity.status, .lost)
        XCTAssertNil(TlsIdentitySigner(lifecycle: TlsIdentityLifecycle(read: { identity.tlsIdentityRead() }, store: nil), identity: identity), "no key, no TLS identity: the caller must not start tls.auth")
    }

    func testAnIdentityWhoseKeychainIsUnavailableHasNoSignerYet() {
        let keychain = Scripted(); keychain.items[MacIdentity.defaultAccount] = (errSecInteractionNotAllowed, nil)
        let identity = MacIdentity(keychain: keychain.access, enclave: Self.noEnclave)
        XCTAssertNil(TlsIdentitySigner(lifecycle: TlsIdentityLifecycle(read: { identity.tlsIdentityRead() }, store: nil), identity: identity))
    }

    func testAnInvalidPublicKeyHasNoSigner() {
        XCTAssertNil(TlsIdentitySigner(testPublicKeyBase64: nil) { _ in .signed(Data()) })
        XCTAssertNil(TlsIdentitySigner(testPublicKeyBase64: "###") { _ in .signed(Data()) })
        XCTAssertNil(TlsIdentitySigner(testPublicKeyBase64: (Data([4]) + Data(repeating: 1, count: 64)).base64EncodedString()) { _ in .signed(Data()) })
    }

    func testEveryExistingOutcomeMapsToExactlyOneCoreOutcome() {
        let expected: [(IdentitySignOutcome, SignOutcome)] = [
            (.signed(Data([1, 2])), .signed(der: Data([1, 2]))),
            (.userInteractionRequired, .userInteractionRequired),
            (.temporarilyUnavailable(.keyStoreLocked), .temporarilyUnavailable(.keyStoreLocked)),
            (.temporarilyUnavailable(.hardwareBusy), .temporarilyUnavailable(.hardwareBusy)),
            (.temporarilyUnavailable(.notYetAvailable), .temporarilyUnavailable(.notYetAvailable)),
            (.permanentFailure(.keyMissing), .permanentFailure(.keyMissing)),
            (.permanentFailure(.keyInvalidated), .permanentFailure(.keyInvalidated)),
            (.permanentFailure(.signatureError), .permanentFailure(.signatureError)),
        ]
        for (existing, core) in expected { XCTAssertEqual(TlsIdentitySigner.map(existing), core) }
    }

    func testEveryNonSignatureOutcomeIsReturnedThroughSign() throws {
        let key = validKey.base64EncodedString()
        for outcome: IdentitySignOutcome in [.userInteractionRequired, .temporarilyUnavailable(.keyStoreLocked), .permanentFailure(.keyMissing)] {
            let signer = try XCTUnwrap(TlsIdentitySigner(testPublicKeyBase64: key) { _ in outcome })
            XCTAssertEqual(signer.sign(message, interaction: .forbidden), TlsIdentitySigner.map(outcome))
        }
    }

    /// S5: a signer built for one key never returns a signature made by another one (the identity was replaced after the signer was built).
    func testASignatureFromAnotherKeyIsNeverHandedToTheProtocol() throws {
        let advertised = P256.Signing.PrivateKey(), replaced = P256.Signing.PrivateKey()
        let signer = try XCTUnwrap(TlsIdentitySigner(testPublicKeyBase64: advertised.publicKey.x963Representation.base64EncodedString()) { [message] _ in
            .signed(try! replaced.signature(for: message).derRepresentation)
        })
        XCTAssertEqual(signer.sign(message, interaction: .forbidden), .permanentFailure(.keyInvalidated))
        let consistent = try XCTUnwrap(TlsIdentitySigner(testPublicKeyBase64: advertised.publicKey.x963Representation.base64EncodedString()) { [message] _ in
            .signed(try! advertised.signature(for: message).derRepresentation)
        })
        guard case .signed = consistent.sign(message, interaction: .forbidden) else { return XCTFail("a signature of the advertised key is returned") }
    }

    func testAMalformedSignatureIsNotHandedToTheProtocol() throws {
        let signer = try XCTUnwrap(TlsIdentitySigner(testPublicKeyBase64: validKey.base64EncodedString()) { _ in .signed(Data([1, 2, 3])) })
        XCTAssertEqual(signer.sign(message, interaction: .forbidden), .permanentFailure(.keyInvalidated))
    }

    func testAnInteractiveRequestIsRefusedWithoutTouchingTheKey() throws {
        var calls = 0
        let signer = try XCTUnwrap(TlsIdentitySigner(testPublicKeyBase64: validKey.base64EncodedString()) { _ in calls += 1; return .signed(Data([1])) })
        XCTAssertEqual(signer.sign(message, interaction: .allowed), .userInteractionRequired)
        XCTAssertEqual(calls, 0, "never converted into a non-interactive signature")
    }

    func testTheKeyIsAskedExactlyOncePerRequest() throws {
        var calls = 0
        let signer = try XCTUnwrap(TlsIdentitySigner(testPublicKeyBase64: validKey.base64EncodedString()) { _ in calls += 1; return .temporarilyUnavailable(.hardwareBusy) })
        _ = signer.sign(message, interaction: .forbidden)
        XCTAssertEqual(calls, 1, "no retry inside the adapter")
    }
}
#endif
