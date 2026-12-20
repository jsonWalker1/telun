import CryptoKit
import Foundation
import LocalAuthentication
import Security

// IDENTITY KEY BACKENDS - how the private half of this Mac's long-term identity is held. The
// handshake never sees a backend: it uses MacIdentity.publicKey (base64 X9.63 P-256) and
// MacIdentity.sign (DER ECDSA-SHA256), which are byte-identical for every backend, so the wire
// format, the pinned identity keys and every transcript stay exactly as they are.

/// How the private key is protected. Reported, never guessed: a software key never claims hardware.
enum IdentityProtection: String, Equatable {
    /// Generated inside the Secure Enclave; the app only holds a wrapped reference that is useless
    /// on any other Mac. The private key cannot be exported.
    case secureEnclave
    /// A P-256 key whose raw bytes are stored in the Keychain (every identity created before
    /// hardware-backed keys, and Macs without a Secure Enclave).
    case software

    var hardwareBacked: Bool { self == .secureEnclave }
}

/// The long-term identity key: a P-256 public key and ECDSA-SHA256 signing.
protocol TelunIdentityKey {
    /// X9.63 uncompressed public key (65 bytes).
    var publicKey: Data { get }
    var protection: IdentityProtection { get }
    /// DER ECDSA-SHA256 signature.
    func signature(for data: Data) throws -> Data
    /// The same signature for a request that must never show a system dialog: a key that would need the user throws instead of asking.
    /// For keys that cannot prompt (every key of this app today) this is `signature(for:)`.
    func signatureNonInteractive(for data: Data) throws -> Data
}

extension TelunIdentityKey {
    func signatureNonInteractive(for data: Data) throws -> Data { try signature(for: data) }
}

// NON-INTERACTIVE SIGNING (tls.auth, docs/architecture/security/tls13/interfaces.md section 3.1). One attempt, never a retry, never another key,
// never a prompt. The outcome says what the caller may do next; the operating-system errors behind it are classified in IdentitySigningError.

enum IdentityTemporaryReason: Equatable { case keyStoreLocked, hardwareBusy, notYetAvailable }
enum IdentityPermanentReason: Equatable { case keyMissing, keyInvalidated, signatureError }

enum IdentitySignOutcome: Equatable {
    /// DER ECDSA-SHA256, byte-identical to `MacIdentity.sign` (which returns it as Base64).
    case signed(Data)
    /// The key would need the user (Touch ID, password); the request was non-interactive and was refused.
    case userInteractionRequired
    case temporarilyUnavailable(IdentityTemporaryReason)
    case permanentFailure(IdentityPermanentReason)
}

enum IdentitySigningError {
    /// Evidence: LocalAuthentication -1004 for a Secure Enclave key that requires the user was OBSERVED on macOS 27.0.1 (lab 2026-12-nonint-sign);
    /// NSOSStatus -25308 for a Secure Enclave key signing while the Mac was locked was OBSERVED (lab M8, key policy WhenUnlocked). The other
    /// mappings follow Apple's documentation or this policy and are NOT observed: an unknown error is temporary, which the reconnect planner bounds
    /// by its consecutive key-failure cap, so a misclassified permanent error costs a few attempts and never an endless loop.
    static func classify(_ error: Error) -> IdentitySignOutcome {
        if let identity = error as? IdentityKeyError {
            switch identity {
            case .malformed: return .permanentFailure(.keyInvalidated)
            case .enclaveRefused: return .temporarilyUnavailable(.hardwareBusy)
            }
        }
        if let crypto = error as? CryptoKitError {
            switch crypto {
            case .incorrectKeySize, .incorrectParameterSize, .invalidParameter: return .permanentFailure(.signatureError)
            default: return .temporarilyUnavailable(.hardwareBusy)
            }
        }
        let ns = error as NSError
        if ns.domain == LAError.errorDomain { return .userInteractionRequired }          // any LocalAuthentication error means the key wants the user
        if ns.domain == NSOSStatusErrorDomain && ns.code == Int(errSecInteractionNotAllowed) { return .temporarilyUnavailable(.keyStoreLocked) }
        return .temporarilyUnavailable(.hardwareBusy)
    }
}

enum IdentitySigning {
    /// The single place that turns one signing attempt into an outcome.
    static func sign(_ data: Data, with key: TelunIdentityKey) -> IdentitySignOutcome {
        do { return .signed(try key.signatureNonInteractive(for: data)) } catch { return IdentitySigningError.classify(error) }
    }
}

enum IdentityKeyError: Error, Equatable {
    /// The stored item is not a valid key (wrong format or checksum). Never replaced automatically.
    case malformed
    /// The Secure Enclave refused the stored reference or could not sign with it.
    case enclaveRefused
}

struct SoftwareIdentityKey: TelunIdentityKey {
    private let key: P256.Signing.PrivateKey
    let protection = IdentityProtection.software

    init(_ key: P256.Signing.PrivateKey) { self.key = key }

    init(rawRepresentation: Data) throws {
        guard let key = try? P256.Signing.PrivateKey(rawRepresentation: rawRepresentation) else { throw IdentityKeyError.malformed }
        self.key = key
    }

    var rawRepresentation: Data { key.rawRepresentation }
    var publicKey: Data { key.publicKey.x963Representation }

    func signature(for data: Data) throws -> Data { try key.signature(for: data).derRepresentation }
}

/// A Secure Enclave P-256 signing key. What is stored is `magic ‖ SHA256(blob) ‖ publicKey ‖ blob`,
/// where `blob` is CryptoKit's `dataRepresentation`: a reference the Secure Enclave of THIS Mac can
/// unwrap, not the private key. The checksum is checked before the blob reaches CryptoKit, because
/// CryptoKit traps (not throws) on some corrupted blobs (measured on an M4, macOS 27); the public key
/// is stored for the same reason and confirmed by a probe signature on every load. The checksum only
/// catches accidental corruption: anyone who can write the Keychain item can recompute it.
struct SecureEnclaveIdentityKey: TelunIdentityKey {
    static let magic = Data("TSE1".utf8)
    private static let checksumBytes = 32
    private static let publicKeyBytes = 65
    private static let probe = Data("bridgey-identity-probe-v1".utf8)

    private let key: SecureEnclave.P256.Signing.PrivateKey
    let publicKey: Data
    let storedRepresentation: Data
    let protection = IdentityProtection.secureEnclave

    static var isAvailable: Bool { SecureEnclave.isAvailable }

    /// A new key inside the Secure Enclave, usable after the first unlock (background reconnects
    /// sign while the screen is locked), on this device only, with no user prompt.
    static func generate() throws -> SecureEnclaveIdentityKey {
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, &error) else {
            throw IdentityKeyError.enclaveRefused
        }
        guard let key = try? SecureEnclave.P256.Signing.PrivateKey(compactRepresentable: false, accessControl: access) else {
            throw IdentityKeyError.enclaveRefused
        }
        return try SecureEnclaveIdentityKey(key: key, publicKey: key.publicKey.x963Representation)
    }

    init(storedRepresentation stored: Data) throws {
        let stored = Data(stored) // offsets below assume startIndex == 0
        let header = Self.magic.count + Self.checksumBytes + Self.publicKeyBytes
        guard stored.count > header, stored.prefix(Self.magic.count) == Self.magic else { throw IdentityKeyError.malformed }
        let checksum = stored.subdata(in: Self.magic.count..<(Self.magic.count + Self.checksumBytes))
        let publicKey = stored.subdata(in: (Self.magic.count + Self.checksumBytes)..<header)
        let blob = stored.subdata(in: header..<stored.count)
        guard Data(SHA256.hash(data: blob)) == checksum,
              (try? P256.Signing.PublicKey(x963Representation: publicKey)) != nil else { throw IdentityKeyError.malformed }
        guard let key = try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob) else { throw IdentityKeyError.enclaveRefused }
        try self.init(key: key, publicKey: publicKey)
    }

    /// Proves that the enclave key really is the private half of `publicKey` before it is used.
    private init(key: SecureEnclave.P256.Signing.PrivateKey, publicKey: Data) throws {
        guard let verifier = try? P256.Signing.PublicKey(x963Representation: publicKey) else { throw IdentityKeyError.malformed }
        guard let signature = try? key.signature(for: Self.probe) else { throw IdentityKeyError.enclaveRefused }
        // The enclave signed, but not as the stored public key: the item is inconsistent, retrying cannot help.
        guard verifier.isValidSignature(signature, for: Self.probe) else { throw IdentityKeyError.malformed }
        let blob = key.dataRepresentation
        self.key = key
        self.publicKey = publicKey
        storedRepresentation = Self.magic + Data(SHA256.hash(data: blob)) + publicKey + blob
    }

    func signature(for data: Data) throws -> Data { try key.signature(for: data).derRepresentation }

    /// Signs with the same Secure Enclave key through a context that is not allowed to interact with the user, so a key that would need
    /// Touch ID or a password fails at once instead of showing a dialog. The key itself, its storage and its access policy are untouched:
    /// only the in-memory reference is re-opened with a non-interactive authentication context for this one call.
    func signatureNonInteractive(for data: Data) throws -> Data { try Self.signNonInteractively(key: key, data: data) }

    static func signNonInteractively(key: SecureEnclave.P256.Signing.PrivateKey, data: Data) throws -> Data {
        let context = LAContext()
        context.interactionNotAllowed = true
        let reopened = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: key.dataRepresentation, authenticationContext: context)
        return try reopened.signature(for: data).derRepresentation
    }
}
