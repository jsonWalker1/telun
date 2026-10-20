#if DEBUG
import CryptoKit
import Foundation

// BLE TRANSPORT POC (experiments/ble-transport-poc, DEBUG builds only) - protocol layer, the
// macOS twin of BlePocProtocol.kt. See that file for the handshake and frame format. Wire
// compatibility: P256 X9.63 public keys, DER ECDSA identity signatures (the production identity),
// RFC 5869 HKDF-SHA256 (32 bytes), AES-GCM with a 12-byte nonce = 4 zero bytes + u64 counter and the
// 9-byte frame header as AAD.

enum PocWire {
    static let version = 1
    static let tcpPort: UInt16 = 42_459
    static let maxFrame = 64 * 1024
    static let serviceUUID = "6B2F0001-8F4A-4A6C-9D1E-B1D6E0C0F0A1"
    static let rxUUID = "6B2F0002-8F4A-4A6C-9D1E-B1D6E0C0F0A1"
    static let txUUID = "6B2F0003-8F4A-4A6C-9D1E-B1D6E0C0F0A1"
    static let typeHandshake: UInt8 = 0
    static let typeSealed: UInt8 = 1

    static func frame(_ payload: Data) -> Data {
        let n = UInt32(payload.count)
        return Data([UInt8(n >> 24 & 0xff), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)]) + payload
    }

    static func handshake(_ json: [String: Any]) -> Data {
        frame(Data([typeHandshake]) + ((try? JSONSerialization.data(withJSONObject: json)) ?? Data()))
    }
}

struct PocFrameError: Error {}

/// Reassembles length-prefixed frames from an ordered byte stream delivered in arbitrary chunks.
final class PocFrameDecoder {
    private var buffer = Data()
    private let maxFrame: Int

    init(maxFrame: Int = PocWire.maxFrame) { self.maxFrame = maxFrame }

    func push(_ chunk: Data) throws -> [Data] {
        buffer.append(chunk)
        var frames: [Data] = []
        var bytes = [UInt8](buffer)
        var offset = 0
        while bytes.count - offset >= 4 {
            let length = Int(bytes[offset]) << 24 | Int(bytes[offset + 1]) << 16 | Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            guard length <= maxFrame else { throw PocFrameError() }
            if bytes.count - offset - 4 < length { break }
            frames.append(Data(bytes[(offset + 4)..<(offset + 4 + length)]))
            offset += 4 + length
        }
        bytes.removeFirst(offset)
        buffer = Data(bytes)
        return frames
    }
}

enum PocCrypto {
    static func nonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
    }

    static func gcmNonce(_ counter: UInt64) -> Data {
        Data(repeating: 0, count: 4) + withUnsafeBytes(of: counter.bigEndian) { Data($0) }
    }

    static func seal(_ key: SymmetricKey, counter: UInt64, aad: Data, plaintext: Data) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: key, nonce: AES.GCM.Nonce(data: gcmNonce(counter)), authenticating: aad)
        return box.ciphertext + box.tag
    }

    static func open(_ key: SymmetricKey, counter: UInt64, aad: Data, sealed: Data) -> Data? {
        guard sealed.count >= 16,
              let box = try? AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: gcmNonce(counter)),
                                                ciphertext: sealed.prefix(sealed.count - 16), tag: sealed.suffix(16)) else { return nil }
        return try? AES.GCM.open(box, using: key, authenticating: aad)
    }

    static func verify(identityKey: String, data: Data, signature: String) -> Bool {
        guard let keyData = Data(base64Encoded: identityKey), let signatureData = Data(base64Encoded: signature),
              let key = try? P256.Signing.PublicKey(x963Representation: keyData),
              let parsed = try? P256.Signing.ECDSASignature(derRepresentation: signatureData) else { return false }
        return key.isValidSignature(parsed, for: data)
    }
}

func pocTranscript(transport: String, initiatorID: String, responderID: String, initiatorEph: String,
                   responderEph: String, initiatorNonce: String, responderNonce: String) -> Data {
    Data(["bridgey-poc-v1", transport, initiatorID, responderID, initiatorEph, responderEph, initiatorNonce, responderNonce]
        .joined(separator: "\0").utf8)
}

/// The authenticated channel of one transport: per-direction keys, strictly sequential counters.
final class PocChannel {
    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    let peerID: String
    let transport: String
    private var sendCounter: UInt64 = 0
    private var receiveCounter: UInt64 = 0
    private(set) var rejected = 0
    private let lock = NSLock()

    init(sendKey: SymmetricKey, receiveKey: SymmetricKey, peerID: String, transport: String) {
        self.sendKey = sendKey
        self.receiveKey = receiveKey
        self.peerID = peerID
        self.transport = transport
    }

    func seal(_ plaintext: Data) -> Data? {
        lock.lock(); defer { lock.unlock() }
        let counter = sendCounter
        sendCounter += 1
        let header = Self.header(counter)
        guard let sealed = try? PocCrypto.seal(sendKey, counter: counter, aad: header, plaintext: plaintext) else { return nil }
        return PocWire.frame(header + sealed)
    }

    /// The plaintext, or nil for anything not the next authentic frame (tampered, replayed, reordered).
    func open(_ payload: Data) -> Data? {
        lock.lock(); defer { lock.unlock() }
        let bytes = [UInt8](payload)
        guard bytes.count >= 9 + 16, bytes[0] == PocWire.typeSealed else { rejected += 1; return nil }
        let counter = bytes[1...8].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard counter == receiveCounter,
              let plain = PocCrypto.open(receiveKey, counter: counter, aad: Data(bytes[0..<9]), sealed: Data(bytes[9...])) else {
            rejected += 1
            return nil
        }
        receiveCounter += 1
        return plain
    }

    static func header(_ counter: UInt64) -> Data { Data([PocWire.typeSealed]) + withUnsafeBytes(of: counter.bigEndian) { Data($0) } }
}

struct PocHandshakeError: Error, Equatable { let reason: String }

/// Initiator side (the Mac). One instance per transport connection attempt.
final class PocInitiator {
    private let localID: String
    /// Any of these trusted deviceIDs may answer (over BLE the Mac does not know which phone is in range).
    private let expectedPeerIDs: Set<String>
    private let sign: (Data) -> String?
    private let trustedKey: (String) -> String?
    private let transport: String
    private let ephemeral = P256.KeyAgreement.PrivateKey()
    private let nonce = PocCrypto.nonce()

    init(localID: String, expectedPeerIDs: Set<String>, sign: @escaping (Data) -> String?,
         trustedKey: @escaping (String) -> String?, transport: String) {
        self.localID = localID
        self.expectedPeerIDs = expectedPeerIDs
        self.sign = sign
        self.trustedKey = trustedKey
        self.transport = transport
    }

    private var eph: String { ephemeral.publicKey.x963Representation.base64EncodedString() }

    func hello() -> [String: Any] { ["t": "hello", "v": PocWire.version, "id": localID, "eph": eph, "n": nonce] }

    func onHello(_ reply: [String: Any]) throws -> (auth: [String: Any], channel: PocChannel) {
        guard let id = reply["id"] as? String, expectedPeerIDs.contains(id) else { throw PocHandshakeError(reason: "unexpected_peer") }
        guard let key = trustedKey(id) else { throw PocHandshakeError(reason: "untrusted_peer") }
        guard let remoteEph = reply["eph"] as? String, let remoteNonce = reply["n"] as? String,
              let signature = reply["sig"] as? String else { throw PocHandshakeError(reason: "bad_hello") }
        let t = pocTranscript(transport: transport, initiatorID: localID, responderID: id, initiatorEph: eph,
                              responderEph: remoteEph, initiatorNonce: nonce, responderNonce: remoteNonce)
        guard PocCrypto.verify(identityKey: key, data: Data("responder".utf8) + t, signature: signature) else {
            throw PocHandshakeError(reason: "bad_signature")
        }
        guard let ownSignature = sign(Data("initiator".utf8) + t) else { throw PocHandshakeError(reason: "identity_unavailable") }
        guard let remoteKeyData = Data(base64Encoded: remoteEph),
              let remoteKey = try? P256.KeyAgreement.PublicKey(x963Representation: remoteKeyData),
              let shared = try? ephemeral.sharedSecretFromKeyAgreement(with: remoteKey),
              let n1 = Data(base64Encoded: nonce), let n2 = Data(base64Encoded: remoteNonce) else {
            throw PocHandshakeError(reason: "bad_hello")
        }
        let salt = Data(SHA256.hash(data: n1 + n2))
        func derive(_ direction: String) -> SymmetricKey {
            shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: Data("bridgey-poc-v1|\(transport)|\(direction)".utf8),
                                           outputByteCount: 32)
        }
        return (["t": "auth", "sig": ownSignature],
                PocChannel(sendKey: derive("i2r"), receiveKey: derive("r2i"), peerID: id, transport: transport))
    }
}

/// Logical-operation state of one logical peer, shared by all its transports.
final class PocPeerState {
    private var seen: [String] = []
    private var seenSet: Set<String> = []
    private var versions: [String: Int64] = [:]
    private let limit: Int
    private(set) var duplicates = 0
    private(set) var stale = 0
    private let lock = NSLock()

    init(limit: Int = 4_096) { self.limit = limit }

    /// "applied", "duplicate" (same operation again) or "stale" (an older version of keyed state).
    func apply(op: String, key: String? = nil, version: Int64? = nil) -> String {
        lock.lock(); defer { lock.unlock() }
        guard seenSet.insert(op).inserted else { duplicates += 1; return "duplicate" }
        seen.append(op)
        if seen.count > limit { seenSet.remove(seen.removeFirst()) }
        if let key, let version {
            if let current = versions[key], version <= current { stale += 1; return "stale" }
            versions[key] = version
        }
        return "applied"
    }

    func version(_ key: String) -> Int64? {
        lock.lock(); defer { lock.unlock() }
        return versions[key]
    }
}
#endif
