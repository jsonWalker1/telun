import CryptoKit
import Foundation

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
}
