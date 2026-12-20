import CryptoKit
import Foundation

enum ProtocolCryptoError: Error {
    case invalidInput
}

/// What two devices derive from one ECDH exchange: the 32-byte session key and the six-digit code a person can compare.
struct PairingMaterial {
    let code: String
    let key: Data
}

/// The "pairing-v1" key schedule and confirmation proof, still the base of the BLE link handshake (BleTransport). The
/// bytes are fixed by `protocol/test-vectors/crypto-v1.properties`, which Android checks against the same file.
enum ProtocolCrypto {
    private static let keyLabel = Data("bridgey-pairing-v1".utf8)
    private static let proofLabel = "bridgey-confirm-v1"

    /// ECDH with the peer's X9.63 public key (base64), then HKDF-SHA-256 salted with the hash of `sessionID`.
    static func material(privateKey: P256.KeyAgreement.PrivateKey, remoteKey: String, sessionID: String) throws -> PairingMaterial {
        guard let raw = Data(base64Encoded: remoteKey) else { throw ProtocolCryptoError.invalidInput }
        let shared = try privateKey.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(x963Representation: raw))
        let derived = shared.hkdfDerivedSymmetricKey(using: SHA256.self,
                                                     salt: Data(SHA256.hash(data: Data(sessionID.utf8))),
                                                     sharedInfo: keyLabel,
                                                     outputByteCount: 32)
        let key = derived.withUnsafeBytes { Data($0) }
        return PairingMaterial(code: shortCode(of: key), key: key)
    }

    /// The first four bytes of the key as a big-endian number, modulo a million, padded to six digits.
    static func shortCode(of key: Data) -> String {
        let number = key.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return String(format: "%06d", number % 1_000_000)
    }

    /// HMAC-SHA-256 under `key` over the label and the three identifiers, NUL-separated; base64.
    static func proof(key: Data, sessionID: String, deviceID: String, identityKey: String) -> String {
        let code = HMAC<SHA256>.authenticationCode(for: transcript(sessionID, deviceID, identityKey), using: SymmetricKey(data: key))
        return Data(code).base64EncodedString()
    }

    /// Constant-time check of a received proof; a proof that is not base64 never matches.
    static func isValid(proof: String, key: Data, sessionID: String, deviceID: String, identityKey: String) -> Bool {
        guard let received = Data(base64Encoded: proof) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(received, authenticating: transcript(sessionID, deviceID, identityKey),
                                                      using: SymmetricKey(data: key))
    }

    private static func transcript(_ sessionID: String, _ deviceID: String, _ identityKey: String) -> Data {
        Data([proofLabel, sessionID, deviceID, identityKey].joined(separator: "\0").utf8)
    }
}
