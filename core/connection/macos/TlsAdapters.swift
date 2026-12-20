import CryptoKit
import Foundation
import TelunTlsAuth

// C2.1: the three ports of the TLS authentication core (docs/architecture/security/tls13/interfaces.md section 2) over the EXISTING trust and identity
// types. Nothing here stores, caches or decides: each call reads the registry or the identity again, so the answer is the state of NOW.
//
// Threading: MacTrustRegistry, the revocation store and MacIdentity are not thread-safe and are used from the main thread by PairingCoordinator. These adapters add
// no lock and no queue; whoever runs a handshake must call them from the same thread (the registry that owns handshakes will run on the main queue, C2-B section 6.1).
//
// NOT solved here (the registration gate of a later C2 step): a pin or a revocation read at one decision point says nothing about the next one. The core re-reads at
// every decision point; the window between a finished `tls.auth` and the registration of the session is closed by the registry, not by these adapters.

/// The one place that turns a stored identity key into the bytes the core compares and verifies with.
enum TlsPublicKey {
    /// `base64` is the form MacTrustRegistry and MacIdentity store (Base64 of an X9.63 point). Strict: only the canonical encoding is accepted (no whitespace, no
    /// missing padding, no stray characters), the point must be an uncompressed P-256 point (65 bytes, 0x04) and must lie on the curve. Anything else is nil;
    /// nothing is repaired, completed or guessed.
    static func validatedX963(base64: String) -> Data? {
        guard let data = Data(base64Encoded: base64), data.base64EncodedString() == base64 else { return nil }
        guard data.count == 65, data.first == 0x04, (try? P256.Signing.PublicKey(x963Representation: data)) != nil else { return nil }
        return data
    }
}

/// PinDirectory over MacTrustRegistry.
///
/// `absent` when: the registry cannot establish trust (`lock`), the device is not pinned under EXACTLY this id (a registry key is a spelling; another spelling of the same
/// UUID is not found), or the stored key is not a valid P-256 point. A Forget removes the pin from memory before it is verified complete, so a device whose Forget
/// is pending has no pin here (MacTrustRegistry.finishRemoval); the revocation itself is a separate port.
///
/// `unavailable` (CR-2) when the main thread does not answer within `MainThreadConfinement.readTimeout`: the store was not READ, which says nothing about the pin.
/// Fail closed either way (the dialer never authenticates), but only `absent` is a permanent failure.
struct TlsPinDirectory: PinDirectory {
    let trust: MacTrustRegistry

    var reportsStoreUnavailability: Bool { true }

    func lookup(deviceID: String) -> PinLookup {
        MainThreadConfinement.read(fallback: .unavailable) {              // MacTrustRegistry is a main-thread type; no answer in time = the store did not answer
            guard trust.lock == nil, let stored = trust.identityKey(for: deviceID),
                  let key = TlsPublicKey.validatedX963(base64: stored) else { return .absent }
            return .pinned(PinnedPeer(deviceID: deviceID, identityKey: key))
        }
    }

    func pinnedPeer(deviceID: String) -> PinnedPeer? {
        if case .pinned(let peer) = lookup(deviceID: deviceID) { return peer }
        return nil
    }
}

/// RevocationView over the durable revocation record. MacTrustRegistry.isRevocationPending reads the record on every call and treats an unreadable record as
/// pending (fail closed); a record that is read and holds no entry for the device is "not pending". The match is by UUID value, as Forget records it.
///
/// `unavailable` (CR-2) when the main thread does not answer in time: the record was not READ. LIMIT: an unreadable Keychain record is still `pending` (MacTrustRegistry cannot
/// tell a transient read failure from a damaged record; that distinction would belong to KeychainRevocation).
struct TlsRevocationView: RevocationView {
    let trust: MacTrustRegistry

    var reportsStoreUnavailability: Bool { true }

    func status(_ deviceID: String) -> RevocationStatus {
        MainThreadConfinement.read(fallback: .unavailable) { trust.isRevocationPending(deviceID) ? .pending : .clear }
    }

    /// Only for callers that need a Boolean (never the core): `unavailable` counts as pending, i.e. it fails closed.
    func isRevocationPending(_ deviceID: String) -> Bool { status(deviceID) != .clear }
}

/// IdentitySigner over MacIdentity.signNonInteractive: one attempt per call, never a dialog, never another key.
///
/// IDENTITY CONSISTENCY (S5): the signer is an immutable snapshot of ONE public key. Every signature is verified with that key before it is returned; a signature that does
/// not verify (the live identity was replaced by Reset Identity after this signer was built) is `permanentFailure(keyInvalidated)` and is never handed to the protocol.
/// So this environment can never advertise one key and sign with another. A new signer, and a new TlsAuthEnvironment, are built after the identity changes.
///
/// `interaction: .allowed` cannot be honoured: no existing API signs interactively for tls.auth. It is refused WITHOUT touching the key (never converted to a
/// non-interactive signature) and reported as `userInteractionRequired`. The core never asks for it today (Machines.swift requests `.forbidden` only).
struct TlsIdentitySigner: IdentitySigner {
    let publicKey: Data
    private let verifier: P256.Signing.PublicKey
    private let signNonInteractive: (Data) -> IdentitySignOutcome
    /// The identity lifecycle this signer belongs to (MANDATORY, C2.6 K4) and the state and epoch it was built in.
    private let lifecycle: TlsIdentityLifecycle
    private let epoch: TlsIdentitySnapshot

    /// The production initializer. The public key this signer advertises, verifies with and is bound to comes from the LIFECYCLE (one snapshot of the identity), never from a
    /// separate read of `identity`: so the signer cannot advertise one key and sign with another, and it cannot exist without a lifecycle. nil unless the identity is ACTIVE.
    init?(lifecycle: TlsIdentityLifecycle, identity: MacIdentity) {
        self.init(lifecycle: lifecycle, signNonInteractive: identity.signNonInteractive)
    }

    private init?(lifecycle: TlsIdentityLifecycle, signNonInteractive: @escaping (Data) -> IdentitySignOutcome) {
        guard case .active(let key, let epochNumber) = lifecycle.authorization(), let verifier = try? P256.Signing.PublicKey(x963Representation: key) else { return nil }
        publicKey = key; self.verifier = verifier
        self.lifecycle = lifecycle; epoch = TlsIdentitySnapshot(state: .active, epoch: epochNumber)
        self.signNonInteractive = signNonInteractive
    }

#if DEBUG
    /// TEST ONLY: a signer over a given public key. With no lifecycle it gets one that never rotates. Not compiled into a release build.
    init?(testPublicKeyBase64 publicKeyBase64: String?, lifecycle: TlsIdentityLifecycle? = nil, signNonInteractive: @escaping (Data) -> IdentitySignOutcome) {
        guard let publicKeyBase64, let key = TlsPublicKey.validatedX963(base64: publicKeyBase64) else { return nil }
        self.init(lifecycle: lifecycle ?? TlsIdentityLifecycle(read: { .present(key) }, store: nil), signNonInteractive: signNonInteractive)
    }
#endif

    func sign(_ message: Data, interaction: SignInteraction) -> SignOutcome {
        // MacIdentity and the lifecycle are main-thread types: the whole signature, checks included, is one main-thread step (C2.6 K1).
        MainThreadConfinement.read(fallback: .temporarilyUnavailable(.notYetAvailable)) {
            guard interaction == .forbidden else { return .userInteractionRequired }
            if let refusal = notAuthorized() { return refusal }                    // a rotation started (or finished): no new signature with this identity
            let outcome = Self.map(signNonInteractive(message))
            guard case .signed(let der) = outcome else { return outcome }
            if let refusal = notAuthorized() { return refusal }                    // a signature made while the identity changed is discarded
            guard let signature = try? P256.Signing.ECDSASignature(derRepresentation: der), verifier.isValidSignature(signature, for: message) else {
                return .permanentFailure(.keyInvalidated)
            }
            return outcome
        }
    }

    /// nil while this signer's identity is the ACTIVE one of its epoch. ROTATING and UNAVAILABLE are temporary refusals; anything else is permanent for this signer (a new one is built).
    private func notAuthorized() -> SignOutcome? {
        let now = lifecycle.snapshot()
        if now == epoch { return nil }
        return now.state == .rotating || now.state == .unavailable ? .temporarilyUnavailable(.notYetAvailable) : .permanentFailure(.keyInvalidated)
    }

    static func map(_ outcome: IdentitySignOutcome) -> SignOutcome {
        switch outcome {
        case .signed(let der): return .signed(der: der)
        case .userInteractionRequired: return .userInteractionRequired
        case .temporarilyUnavailable(let reason):
            switch reason {
            case .keyStoreLocked: return .temporarilyUnavailable(.keyStoreLocked)
            case .hardwareBusy: return .temporarilyUnavailable(.hardwareBusy)
            case .notYetAvailable: return .temporarilyUnavailable(.notYetAvailable)
            }
        case .permanentFailure(let reason):
            switch reason {
            case .keyMissing: return .permanentFailure(.keyMissing)
            case .keyInvalidated: return .permanentFailure(.keyInvalidated)
            case .signatureError: return .permanentFailure(.signatureError)
            }
        }
    }
}
