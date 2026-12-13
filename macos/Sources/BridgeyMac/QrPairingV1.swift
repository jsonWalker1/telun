import Foundation

// The QR payload of docs/QR_PAIRING_V1.md §3.2 (`bridgey://pair?v=1&…`): what the Mac shows and the phone scans. Since TLS step 5 the
// pairing itself is pair-v1 over TLS (docs/architecture/security/tls13/pairing-tls.md); the QR v1 handshake, its key schedule and the
// qrpair.* messages are gone. The payload bytes are still pinned by protocol/test-vectors/qr-pairing-v1.json. Android: QrPairingV1.kt.

enum QrPairingV1 {
    // MARK: - §3.2 QR payload

    struct Payload: Equatable {
        /// Pairing attempt id (16 bytes): a lookup handle, not a secret.
        let pid: Data
        /// One-time pairing secret `ps` (32 bytes): key material only, never logged or shown.
        let secret: Data
        /// The 16 bytes of the Mac's deviceId UUID (`mid`).
        let macID: Data
        /// SHA-256 of the Mac's identity key, X9.63 uncompressed (`mfp`).
        let macFingerprint: Data

        var uri: String {
            "bridgey://pair?v=1&p=\(base64URL(pid))&s=\(base64URL(secret))&m=\(base64URL(macID))&f=\(base64URL(macFingerprint))"
        }
    }

    enum ScanResult: Equatable {
        case payload(Payload)
        /// Anything that is not exactly this grammar: "Not a Bridgey pairing code".
        case notBridgey
        /// A Bridgey pairing code of another version: "Update Bridgey on this phone".
        case newerVersion
    }

    /// The exact grammar of §3.2 on the raw scanned string: no URI library, no percent-decoding, fixed
    /// key order, canonical unpadded base64url of exact sizes (L8).
    static func scan(_ raw: String) -> ScanResult {
        let prefix = "bridgey://pair?v="
        guard raw.hasPrefix(prefix) else { return .notBridgey }
        let rest = raw.dropFirst(prefix.count)
        guard rest.hasPrefix("1&") else {
            // Same prefix, another version digit(s): a newer Bridgey made this code.
            let digits = rest.prefix(while: { $0.isASCII && $0.isNumber })
            return !digits.isEmpty && rest.dropFirst(digits.count).hasPrefix("&") ? .newerVersion : .notBridgey
        }
        let fields = rest.dropFirst(2).split(separator: "&", omittingEmptySubsequences: false)
        guard fields.count == 4 else { return .notBridgey }
        var values: [Data] = []
        for (field, (key, size)) in zip(fields, [("p", 16), ("s", 32), ("m", 16), ("f", 32)]) {
            guard field.hasPrefix("\(key)="), let value = decodeBase64URL(String(field.dropFirst(2)), size: size) else {
                return .notBridgey
            }
            values.append(value)
        }
        return .payload(Payload(pid: values[0], secret: values[1], macID: values[2], macFingerprint: values[3]))
    }

    /// The 16 bytes of a UUID string (for comparing ID_M with `mid` by value, L3).
    static func uuidBytes(_ string: String) -> Data? {
        guard let uuid = UUID(uuidString: string) else { return nil }
        return withUnsafeBytes(of: uuid.uuid) { Data($0) }
    }

    // MARK: - base64 (canonical and exact-size)

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decodeBase64URL(_ text: String, size: Int) -> Data? {
        guard text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        var standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        standard += String(repeating: "=", count: (4 - standard.count % 4) % 4)
        guard let data = Data(base64Encoded: standard), data.count == size, base64URL(data) == text else { return nil }
        return data
    }
}
