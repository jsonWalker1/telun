import CryptoKit
import Foundation

// QR PAIRING V1 - the pure protocol core of docs/QR_PAIRING_V1.md §3-§5: the QR payload, the canonical
// transcript (TLV), the TLS 1.3-style key schedule keyed by the QR secret, the binder, Finished and Done
// MACs, the check code, the hand-over to the v1 session, the one-record AEAD per direction, point
// validation and the strict decoders for the qrpair.* messages and the encrypted auth records.
//
// Nothing here touches the network, a session, the trust store or the UI (phase 1). Every byte is
// pinned by protocol/test-vectors/qr-pairing-v1.json, which an independent stdlib-only Python
// reference produces (protocol/tools/qr_pairing_v1_reference.py). The Android mirror is QrPairingV1.kt.

enum QrPairingV1 {
    static let label = "bridgey-qr1"
    static let version: UInt8 = 1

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

    // MARK: - §4.2 transcript

    static func item(_ tag: UInt8, _ value: Data) -> Data {
        precondition(value.count <= 0xFFFF)
        return Data([tag, UInt8(value.count >> 8), UInt8(value.count & 0xFF)]) + value
    }

    /// CTX: label, version, pid, mid, mfp and the handshake id, in this order.
    static func context(pid: Data, macID: Data, macFingerprint: Data, handshakeID: String) -> Data {
        item(0x01, Data(label.utf8)) + item(0x02, Data([version])) + item(0x03, pid) + item(0x04, macID)
            + item(0x05, macFingerprint) + item(0x06, Data(handshakeID.utf8))
    }

    /// TH(...) = SHA-256 of the concatenation.
    static func transcriptHash(_ parts: Data...) -> Data {
        var hash = SHA256()
        parts.forEach { hash.update(data: $0) }
        return Data(hash.finalize())
    }

    // MARK: - §5.1 functions

    static let empty = Data(SHA256.hash(data: Data()))

    static func extract(salt: Data, ikm: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: ikm, using: SymmetricKey(data: salt)))
    }

    static func expandLabel(_ secret: Data, _ label: String, context: Data, length: Int) -> Data {
        let full = Data("\(Self.label) \(label)".utf8)
        var info = Data([UInt8(length >> 8), UInt8(length & 0xFF), UInt8(full.count)])
        info += full
        info.append(UInt8(context.count))
        info += context
        return HKDF<SHA256>.expand(pseudoRandomKey: SymmetricKey(data: secret), info: info, outputByteCount: length)
            .withUnsafeBytes { Data($0) }
    }

    static func deriveSecret(_ secret: Data, _ label: String, transcript: Data) -> Data {
        expandLabel(secret, label, context: transcript, length: 32)
    }

    static func mac(_ key: Data, _ data: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
    }

    /// Constant-time comparison for every MAC (§5.4).
    static func macEquals(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// Constant-time comparison of an M1 `pid` with the offer's (§6.3 step 4, B-4). Both are 16 bytes;
    /// any other size never matches.
    static func pidEquals(_ a: Data, _ b: Data) -> Bool {
        a.count == 16 && b.count == 16 && macEquals(a, b)
    }

    // MARK: - §5.2-§5.5 key schedule

    struct DirectionKeys {
        let secret: Data
        let key: Data
        let iv: Data
        let finishedKey: Data

        init(secret: Data) {
            self.secret = secret
            key = expandLabel(secret, "key", context: Data(), length: 32)
            iv = expandLabel(secret, "iv", context: Data(), length: 12)
            finishedKey = expandLabel(secret, "finished", context: Data(), length: 32)
        }
    }

    /// From the QR secret alone: ES and the binder (§5.3). `binderFinishedKey` can be computed when the
    /// offer is created, so a wrong binder costs one HMAC.
    struct EarlySecret {
        let es: Data
        let binderKey: Data
        let binderFinishedKey: Data

        init(pairingSecret: Data) {
            es = extract(salt: Data(count: 32), ikm: pairingSecret)
            binderKey = deriveSecret(es, "init binder", transcript: empty)
            binderFinishedKey = expandLabel(binderKey, "finished", context: Data(), length: 32)
        }

        /// binder = HMAC(binder_finished, SHA-256(CTX || T_1')).
        func binder(context: Data, phoneEphemeralKey: Data, phoneNonce: Data) -> Data {
            mac(binderFinishedKey, transcriptHash(context, item(0x10, phoneEphemeralKey) + item(0x11, phoneNonce)))
        }

        /// HS, both directions and MS once the ECDH secret Z and TH2 exist.
        func handshake(sharedSecret z: Data, th2: Data) -> Handshake {
            let hs = extract(salt: deriveSecret(es, "derived", transcript: empty), ikm: z)
            return Handshake(
                hs: hs,
                macToPhone: DirectionKeys(secret: deriveSecret(hs, "m2p hs", transcript: th2)),
                phoneToMac: DirectionKeys(secret: deriveSecret(hs, "p2m hs", transcript: th2)),
                master: extract(salt: deriveSecret(hs, "derived", transcript: empty), ikm: Data(count: 32))
            )
        }
    }

    struct Handshake {
        let hs: Data
        let macToPhone: DirectionKeys
        let phoneToMac: DirectionKeys
        let master: Data

        func doneMac(th4: Data) -> Data { mac(deriveSecret(master, "m2p done", transcript: th4), th4) }

        /// DONE_P is over TH(T_1..T_5) but keyed from TH4 (§5.2, §5.4).
        func donePhone(th4: Data, th5: Data) -> Data { mac(deriveSecret(master, "p2m done", transcript: th4), th5) }

        /// The check code shown on both screens: 6 digits (§5.5). Not a secret, never logged.
        func checkCode(th4: Data) -> UInt32 {
            expandLabel(master, "display check", context: th4, length: 4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } % 1_000_000
        }

        /// The v1 session key (Session.pairingKey) of the session that follows (decision B).
        func sessionKey(th4: Data) -> Data { deriveSecret(master, "v1 session key", transcript: th4) }

        /// The v1 session id: a lowercase version-4-shaped UUID (the channels convert it to 16 bytes).
        func sessionID(th4: Data) -> String {
            var bytes = [UInt8](expandLabel(master, "v1 session id", context: th4, length: 16))
            bytes[6] = (bytes[6] & 0x0F) | 0x40
            bytes[8] = (bytes[8] & 0x3F) | 0x80
            let hex = bytes.map { String(format: "%02x", $0) }.joined()
            let parts = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { range -> String in
                String(hex[hex.index(hex.startIndex, offsetBy: range.lowerBound)..<hex.index(hex.startIndex, offsetBy: range.upperBound)])
            }
            return parts.joined(separator: "-")
        }
    }

    /// The signed bytes: a role-specific context string, a zero byte and the transcript hash, in the shape
    /// of TLS CertificateVerify (§5.4). The two contexts never cross with each other or bridgey-auth-v1.
    static func signatureInput(mac: Bool, transcriptHash: Data) -> Data {
        Data((mac ? "bridgey-qr1 mac signature" : "bridgey-qr1 phone signature").utf8) + Data([0]) + transcriptHash
    }

    // MARK: - D2: one AES-256-GCM record per direction, nonce = IV

    static func macAuthAAD(pid: Data) -> Data { Data("bridgey-qr1 mac_auth".utf8) + pid }
    static func phoneAuthAAD(pid: Data) -> Data { Data("bridgey-qr1 phone_auth".utf8) + pid }

    /// B-4: each direction key seals exactly one record (nonce = IV). The first call consumes the sealer,
    /// whether or not sealing succeeds; every later call throws `alreadyUsed`.
    final class OneShotSealer {
        enum Failure: Error { case alreadyUsed }

        private let keys: DirectionKeys
        private var used = false

        init(keys: DirectionKeys) { self.keys = keys }

        func seal(_ plaintext: Data, aad: Data) throws -> Data {
            guard !used else { throw Failure.alreadyUsed }
            used = true
            return try QrPairingV1.seal(plaintext, keys: keys, aad: aad)
        }
    }

    /// Only through `OneShotSealer`, so no key seals twice.
    fileprivate static func seal(_ plaintext: Data, keys: DirectionKeys, aad: Data) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: SymmetricKey(data: keys.key), nonce: AES.GCM.Nonce(data: keys.iv),
                                   authenticating: aad)
        return box.ciphertext + box.tag
    }

    static func open(_ record: Data, keys: DirectionKeys, aad: Data) -> Data? {
        guard record.count > 16, record.count <= maxRecordBytes,
              let nonce = try? AES.GCM.Nonce(data: keys.iv),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: record.dropLast(16), tag: record.suffix(16)) else { return nil }
        return try? AES.GCM.open(box, using: SymmetricKey(data: keys.key), authenticating: aad)
    }

    static let maxRecordBytes = 512

    // MARK: - §5.2 point validation and ECDH (OQ-6)

    /// The P-256 field prime p, big-endian.
    private static let fieldPrime: [UInt8] = [
        0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
    ]

    /// §5.2 encoding checks done here rather than left to CryptoKit (B-1): 65 bytes, prefix 0x04 and
    /// both coordinates < p. The curve equation is checked by CryptoKit's import.
    static func hasValidPointEncoding(_ raw: Data) -> Bool {
        guard raw.count == 65, raw.first == 0x04 else { return false }
        let bytes = [UInt8](raw)
        // Big-endian comparison: the first differing byte decides.
        func belowPrime(_ coordinate: ArraySlice<UInt8>) -> Bool {
            for (byte, prime) in zip(coordinate, fieldPrime) where byte != prime { return byte < prime }
            return false
        }
        return belowPrime(bytes[1..<33]) && belowPrime(bytes[33..<65])
    }

    /// A peer's ephemeral key: a valid encoding (above) of a point that CryptoKit accepts as on P-256.
    static func ephemeralKey(_ raw: Data) -> P256.KeyAgreement.PublicKey? {
        guard hasValidPointEncoding(raw) else { return nil }
        return try? P256.KeyAgreement.PublicKey(x963Representation: raw)
    }

    /// A peer's identity key (IK_M / IK_P), validated the same way as an ephemeral key.
    static func identityKey(_ raw: Data) -> P256.Signing.PublicKey? {
        guard hasValidPointEncoding(raw) else { return nil }
        return try? P256.Signing.PublicKey(x963Representation: raw)
    }

    /// Z = x-coordinate of ECDH, 32 bytes; an invalid point or an all-zero Z aborts (nil).
    static func sharedSecret(_ privateKey: P256.KeyAgreement.PrivateKey, peer raw: Data) -> Data? {
        guard let peer = ephemeralKey(raw), let shared = try? privateKey.sharedSecretFromKeyAgreement(with: peer) else { return nil }
        let z = shared.withUnsafeBytes { Data($0) }
        return z.count == 32 && z.contains(where: { $0 != 0 }) ? z : nil
    }

    // MARK: - §4.3 encrypted auth payloads (T_3, T_4)

    struct Authentication: Equatable {
        /// The exact deviceId string carried in ID_M / ID_P (36 characters).
        let deviceID: String
        let name: String
        /// X9.63 identity key, 65 bytes.
        let identityKey: Data
        /// DER ECDSA signature (SIG_M / SIG_P value).
        let signature: Data
        /// FIN_M / FIN_P value (32 bytes).
        let finished: Data
        /// The ID_* items exactly as received, for the transcript.
        let identityItems: Data
        /// The signature item exactly as received, for the transcript.
        let signatureItem: Data
    }

    /// T_3 = ID_M || SIG_M || FIN_M; T_4 adds the platform item (0x45 = "android"). Exact items, order and
    /// sizes; anything else is rejected (nil).
    static func parseAuthentication(_ plaintext: Data, mac: Bool) -> Authentication? {
        var items: [(tag: UInt8, value: Data, raw: Data)] = []
        var index = plaintext.startIndex
        while index < plaintext.endIndex {
            guard plaintext.endIndex - index >= 3 else { return nil }
            let tag = plaintext[index]
            let length = Int(plaintext[index + 1]) << 8 | Int(plaintext[index + 2])
            let start = index + 3
            guard plaintext.endIndex - start >= length else { return nil }
            items.append((tag, Data(plaintext[start..<start + length]), Data(plaintext[index..<start + length])))
            index = start + length
        }
        let tags: [UInt8] = mac ? [0x30, 0x31, 0x32, 0x33, 0x34] : [0x40, 0x41, 0x42, 0x45, 0x43, 0x44]
        guard items.map(\.tag) == tags else { return nil }
        let value = Dictionary(uniqueKeysWithValues: items.map { ($0.tag, $0.value) })
        let base: UInt8 = mac ? 0x30 : 0x40
        guard let idData = value[base], idData.count == 36, let id = String(data: idData, encoding: .ascii),
              UUID(uuidString: id) != nil,
              let nameData = value[base + 1], (1...64).contains(nameData.count),
              let name = String(data: nameData, encoding: .utf8),
              let key = value[base + 2], identityKey(key) != nil,
              let signature = value[base + 3], (8...72).contains(signature.count),
              let finished = value[base + 4], finished.count == 32 else { return nil }
        if !mac {
            // N6: the phone's deviceId travels in lowercase; the platform item says "android" (decision A).
            guard id == id.lowercased(), value[0x45] == Data("android".utf8) else { return nil }
        }
        let identityCount = mac ? 3 : 4
        let identityItems = items.prefix(identityCount).reduce(Data()) { $0 + $1.raw }
        let signatureItem = items[identityCount].raw
        return Authentication(deviceID: id, name: name, identityKey: key, signature: signature, finished: finished,
                              identityItems: identityItems, signatureItem: signatureItem)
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

    /// Standard base64 with padding, canonical (re-encodes to the same text) and of an allowed size.
    static func decodeBase64(_ text: String, sizes: ClosedRange<Int>) -> Data? {
        guard let data = Data(base64Encoded: text), sizes.contains(data.count), data.base64EncodedString() == text else { return nil }
        return data
    }
}

// MARK: - §4.1, §4.3 strict qrpair.* messages (N5)

/// One qrpair.* line, decoded strictly from the raw text: exact keys for its kind (unknown or duplicate
/// keys rejected), `v` only as the JSON number 1, canonical base64 of exact sizes, a lowercase UUID as
/// the handshake id. Not the app's lenient PairingMessage decoder.
enum QrPairingMessage: Equatable {
    case initiate(handshakeID: String, pid: Data, ephemeralKey: Data, nonce: Data, binder: Data)
    case response(handshakeID: String, ephemeralKey: Data, nonce: Data)
    case macAuth(handshakeID: String, record: Data)
    case phoneAuth(handshakeID: String, record: Data)
    case done(handshakeID: String, mac: Data)
    case reject(handshakeID: String, reason: RejectReason)

    enum RejectReason: String, CaseIterable {
        case expiredOrUnknown = "expired_or_unknown", busy, declined, failed, unsupported
    }

    static let kinds: Set<String> = ["qrpair.init", "qrpair.resp", "qrpair.mac_auth", "qrpair.phone_auth", "qrpair.done", "qrpair.reject"]

    var handshakeID: String {
        switch self {
        case let .initiate(id, _, _, _, _), let .response(id, _, _), let .macAuth(id, _), let .phoneAuth(id, _),
             let .done(id, _), let .reject(id, _):
            return id
        }
    }

    static func decode(_ line: String) -> QrPairingMessage? {
        guard line.utf8.count <= 65_536, let object = StrictJSON.object(line),
              case let .string(kind)? = object["kind"], case let .string(id)? = object["sessionId"],
              isLowercaseUUID(id) else { return nil }
        func keys(_ expected: Set<String>) -> Bool { Set(object.keys) == expected.union(["kind", "sessionId"]) }
        func bytes(_ key: String, _ sizes: ClosedRange<Int>) -> Data? {
            guard case let .string(text)? = object[key] else { return nil }
            return QrPairingV1.decodeBase64(text, sizes: sizes)
        }
        switch kind {
        case "qrpair.init":
            guard keys(["v", "pid", "ephemeralKey", "nonce", "binder"]), case .integer(1)? = object["v"],
                  let pid = bytes("pid", 16...16), let key = bytes("ephemeralKey", 65...65),
                  let nonce = bytes("nonce", 32...32), let binder = bytes("binder", 32...32) else { return nil }
            return .initiate(handshakeID: id, pid: pid, ephemeralKey: key, nonce: nonce, binder: binder)
        case "qrpair.resp":
            guard keys(["ephemeralKey", "nonce"]), let key = bytes("ephemeralKey", 65...65),
                  let nonce = bytes("nonce", 32...32) else { return nil }
            return .response(handshakeID: id, ephemeralKey: key, nonce: nonce)
        case "qrpair.mac_auth", "qrpair.phone_auth":
            guard keys(["record"]), let record = bytes("record", 17...QrPairingV1.maxRecordBytes) else { return nil }
            return kind == "qrpair.mac_auth" ? .macAuth(handshakeID: id, record: record) : .phoneAuth(handshakeID: id, record: record)
        case "qrpair.done":
            guard keys(["mac"]), let mac = bytes("mac", 32...32) else { return nil }
            return .done(handshakeID: id, mac: mac)
        case "qrpair.reject":
            guard keys(["reason"]), case let .string(text)? = object["reason"], let reason = RejectReason(rawValue: text) else { return nil }
            return .reject(handshakeID: id, reason: reason)
        default:
            return nil
        }
    }

    /// The line to send: fixed key order, standard base64 with padding.
    var encoded: String {
        func field(_ key: String, _ value: String) -> String { "\"\(key)\":\"\(value)\"" }
        let parts: [String]
        switch self {
        case let .initiate(id, pid, key, nonce, binder):
            parts = [field("kind", "qrpair.init"), field("sessionId", id), "\"v\":1", field("pid", pid.base64EncodedString()),
                     field("ephemeralKey", key.base64EncodedString()), field("nonce", nonce.base64EncodedString()),
                     field("binder", binder.base64EncodedString())]
        case let .response(id, key, nonce):
            parts = [field("kind", "qrpair.resp"), field("sessionId", id), field("ephemeralKey", key.base64EncodedString()),
                     field("nonce", nonce.base64EncodedString())]
        case let .macAuth(id, record):
            parts = [field("kind", "qrpair.mac_auth"), field("sessionId", id), field("record", record.base64EncodedString())]
        case let .phoneAuth(id, record):
            parts = [field("kind", "qrpair.phone_auth"), field("sessionId", id), field("record", record.base64EncodedString())]
        case let .done(id, mac):
            parts = [field("kind", "qrpair.done"), field("sessionId", id), field("mac", mac.base64EncodedString())]
        case let .reject(id, reason):
            parts = [field("kind", "qrpair.reject"), field("sessionId", id), field("reason", reason.rawValue)]
        }
        return "{" + parts.joined(separator: ",") + "}"
    }

    static func isLowercaseUUID(_ text: String) -> Bool {
        text.count == 36 && text == text.lowercased() && UUID(uuidString: text) != nil
    }
}

/// A minimal strict JSON reader for the flat qrpair.* objects: printable ASCII only (§4.1, B-2), string
/// keys, values that are strings without escapes or non-negative integers; no nesting, no true/false/null,
/// no fractions or exponents, no duplicate keys, nothing after the object.
enum StrictJSON {
    enum Value: Equatable {
        case string(String)
        case integer(Int)
    }

    static func object(_ text: String) -> [String: Value]? {
        // B-2: checked on the raw bytes first, so keys compare byte for byte and no Unicode equivalence
        // (U+212A KELVIN SIGN == "K" for Swift strings) can make two different keys equal.
        guard text.utf8.allSatisfy({ (0x20...0x7E).contains($0) }) else { return nil }
        var scalars = Array(text.unicodeScalars)[...]
        func skipSpace() { while scalars.first == " " { scalars.removeFirst() } }
        func take(_ c: Unicode.Scalar) -> Bool {
            skipSpace()
            guard scalars.first == c else { return false }
            scalars.removeFirst()
            return true
        }
        func string() -> String? {
            guard take("\"") else { return nil }
            var out = String.UnicodeScalarView()
            while let c = scalars.first {
                scalars.removeFirst()
                if c == "\"" { return String(out) }
                guard c != "\\", c.value >= 0x20 else { return nil }
                out.append(c)
            }
            return nil
        }
        var result: [String: Value] = [:]
        guard take("{") else { return nil }
        if !take("}") {
            repeat {
                guard let key = string(), take(":"), result[key] == nil else { return nil }
                skipSpace()
                if scalars.first == "\"" {
                    guard let value = string() else { return nil }
                    result[key] = .string(value)
                } else {
                    var digits = ""
                    while let c = scalars.first, ("0"..."9").contains(c) { digits.unicodeScalars.append(c); scalars.removeFirst() }
                    guard !digits.isEmpty, digits == "0" || !digits.hasPrefix("0"), digits.count <= 9, let number = Int(digits) else { return nil }
                    result[key] = .integer(number)
                }
            } while take(",")
            guard take("}") else { return nil }
        }
        skipSpace()
        return scalars.isEmpty ? result : nil
    }
}
