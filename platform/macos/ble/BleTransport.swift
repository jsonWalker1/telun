import CryptoKit
import Foundation

// BLE TRANSPORT (Phase B1, off by default) - pure protocol layer: GATT byte-stream framing, the link
// handshake and the sealed link channel. Byte-for-byte the same as android/.../BleTransport.kt.
// No CoreBluetooth here (unit tests).
//
// A BLE link is an extra authenticated transport channel to an ALREADY TRUSTED device. It is not a
// session: PeerSessionManager, pairing, features and routing never see it. Trust comes only from the
// existing trust registry and identity keys, and the handshake reuses the production primitives of a
// trusted reconnect (docs/protocol.md "BLE link (ble.link.v1)"):
//   Mac (initiator)  -> ble.offer   {linkId, deviceId, publicKey}                     (ephemeral P-256)
//   phone (responder)-> ble.answer  {linkId, deviceId, publicKey, identityKey, proof, signature}
//   Mac              -> ble.confirm {linkId, deviceId, identityKey, proof, signature}
//   phone            -> sealed {"t":"ready"}  (key confirmation; the Mac uses the link only after it)
// key       = ProtocolCrypto.material(ephemeral ECDH, sessionID = linkId)  ("bridgey-pairing-v1")
// proof     = ProtocolCrypto.proof(key, linkId, ownDeviceId, ownIdentityKey)
// signature = identity signature over "bridgey-ble-auth-v1" \0 linkId \0 macId \0 phoneId \0 macEph \0 phoneEph
//             (production "bridgey-auth-v1" transcript shape, own label: never valid for a TCP session)
// keys      = ChannelSecurity.deriveChannelKey(key, linkId, "ble", "i2r" | "r2i")
// frames    = [0x01][12-byte nonce][AES-GCM(u64 sequence || JSON)] - ChannelSecurity.seal/open; the
//             sequence must be exactly the next one (replay / reorder / drop -> the link is closed).
// An identity key must EQUAL the pinned one: a device that is not trusted never gets past the offer.

enum BleWire {
    static let version = 1
    /// Distinct from the debug-only POC service: both can never answer for each other.
    static let serviceUUID = "8f700001-bbf7-48b7-b961-96ea99d3934c"
    /// Central (Mac) writes its byte stream here (write without response).
    static let rxUUID = "8f700002-bbf7-48b7-b961-96ea99d3934c"
    /// Peripheral (phone) notifies its byte stream here.
    static let txUUID = "8f700003-bbf7-48b7-b961-96ea99d3934c"

    /// P5: the only application kinds a Mac accepts over a link (the BLE table of PeerDelivery). Security work must not
    /// widen this; KVM, files and video never travel over BLE (BleTransportTests pins the set).
    static let macAcceptedMessageKinds: Set<String> = PeerDelivery.bleKindsPhoneToMac

    static let typeHandshake: UInt8 = 0
    static let typeSealed: UInt8 = 1
    /// Small messages only (BLE carries ~14 KB/s, measured).
    static let maxFrame = 16 * 1024
    /// Before authentication nothing larger than a handshake message is accepted.
    static let maxHandshakeFrame = 2 * 1024
    static let transcriptLabel = "bridgey-ble-auth-v1"
    static let keyPurpose = "ble"

    /// An attribute value is at most 512 bytes even when more would fit (514 corrupted the stream - measured).
    static func chunkSize(maximumWrite: Int) -> Int { min(512, max(20, maximumWrite)) }

    /// u32 big-endian length, then the payload. Nil for a payload over `maxFrame`.
    static func frame(_ payload: Data) -> Data? {
        guard payload.count <= maxFrame else { return nil }
        let n = UInt32(payload.count)
        return Data([UInt8(n >> 24 & 0xff), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)]) + payload
    }

    static func handshake(_ message: [String: Any]) -> Data? {
        guard let json = try? JSONSerialization.data(withJSONObject: message, options: [.sortedKeys]) else { return nil }
        return frame(Data([typeHandshake]) + json)
    }

    /// P5: an application message carried over a link: the same plaintext payload the TCP session
    /// would encrypt, for an explicitly enabled kind only. Small messages only.
    static let maxMessagePlaintext = 8 * 1024

    static func appMessage(kind: String, plaintext: Data) -> [String: Any]? {
        guard plaintext.count <= maxMessagePlaintext, let text = String(data: plaintext, encoding: .utf8) else { return nil }
        return ["t": "msg", "kind": kind, "p": text]
    }

    /// The (kind, plaintext) of a received application message, or nil for a kind this side does
    /// not accept over the link or an oversized / malformed one.
    static func parseAppMessage(_ message: [String: Any], accepted: Set<String>) -> (kind: String, plaintext: Data)? {
        guard message["t"] as? String == "msg", let kind = message["kind"] as? String, accepted.contains(kind),
              let text = message["p"] as? String else { return nil }
        let plaintext = Data(text.utf8)
        guard plaintext.count <= maxMessagePlaintext else { return nil }
        return (kind, plaintext)
    }

    static func transcript(linkID: String, initiatorID: String, responderID: String, initiatorEph: String, responderEph: String) -> Data {
        var result = Data()
        for (index, part) in [transcriptLabel, linkID, initiatorID, responderID, initiatorEph, responderEph].enumerated() {
            if index > 0 { result.append(0) }
            result.append(contentsOf: Array(part.utf8))
        }
        return result
    }
}

enum BleFrameError: Error, Equatable {
    case badFrameLength
}

/// Reassembles length-prefixed frames from an ordered byte stream delivered in arbitrary chunks.
struct BleFrameDecoder {
    private var buffer = Data()
    /// Raised to `BleWire.maxFrame` once the link is authenticated.
    var maxFrame = BleWire.maxHandshakeFrame

    mutating func push(_ chunk: Data) throws -> [Data] {
        buffer.append(chunk)
        var frames: [Data] = []
        var offset = buffer.startIndex
        while buffer.endIndex - offset >= 4 {
            let length = Int(buffer[offset]) << 24 | Int(buffer[offset + 1]) << 16 | Int(buffer[offset + 2]) << 8 | Int(buffer[offset + 3])
            guard (1...maxFrame).contains(length) else { throw BleFrameError.badFrameLength }
            guard buffer.endIndex - offset - 4 >= length else { break }
            frames.append(Data(buffer[(offset + 4)..<(offset + 4 + length)]))
            offset += 4 + length
        }
        buffer = Data(buffer[offset...])
        guard buffer.count <= maxFrame + 4 else { throw BleFrameError.badFrameLength }
        return frames
    }
}

/// One direction pair of an authenticated link: per-direction keys, strictly sequential frames.
final class BleLinkCipher {
    private let sendKey: Data
    private let receiveKey: Data
    private var sendSequence: UInt64 = 0
    private var receiveSequence: UInt64 = 0

    init(sendKey: Data, receiveKey: Data) {
        self.sendKey = sendKey
        self.receiveKey = receiveKey
    }

    static func forInitiator(key: Data, linkID: String) -> BleLinkCipher {
        BleLinkCipher(
            sendKey: ChannelSecurity.deriveChannelKey(pairingKey: key, sessionId: linkID, purpose: BleWire.keyPurpose, direction: "i2r"),
            receiveKey: ChannelSecurity.deriveChannelKey(pairingKey: key, sessionId: linkID, purpose: BleWire.keyPurpose, direction: "r2i")
        )
    }

    static func forResponder(key: Data, linkID: String) -> BleLinkCipher {
        BleLinkCipher(
            sendKey: ChannelSecurity.deriveChannelKey(pairingKey: key, sessionId: linkID, purpose: BleWire.keyPurpose, direction: "r2i"),
            receiveKey: ChannelSecurity.deriveChannelKey(pairingKey: key, sessionId: linkID, purpose: BleWire.keyPurpose, direction: "i2r")
        )
    }

    /// The framed sealed message, or nil when it cannot be encoded or is too large.
    func seal(_ message: [String: Any]) -> Data? {
        guard let json = try? JSONSerialization.data(withJSONObject: message, options: [.sortedKeys]) else { return nil }
        var plaintext = Data(count: 8)
        for i in 0..<8 { plaintext[i] = UInt8(sendSequence >> (56 - 8 * UInt64(i)) & 0xff) }
        plaintext.append(json)
        guard let sealed = ChannelSecurity.seal(key: sendKey, plaintext: plaintext),
              let frame = BleWire.frame(Data([BleWire.typeSealed]) + sealed.nonce + sealed.ciphertext) else { return nil }
        sendSequence += 1
        return frame
    }

    /// The message, or nil for anything that is not the next authentic frame (the caller closes the link).
    func open(_ payload: Data) -> [String: Any]? {
        let nonceBytes = 12
        guard payload.count >= 1 + nonceBytes + 8 + 16, payload[payload.startIndex] == BleWire.typeSealed else { return nil }
        let body = payload.dropFirst()
        let nonce = Data(body.prefix(nonceBytes))
        guard let plaintext = ChannelSecurity.open(key: receiveKey, nonce: nonce, ciphertext: Data(body.dropFirst(nonceBytes))),
              plaintext.count >= 8 else { return nil }
        let bytes = [UInt8](plaintext)
        let sequence = bytes[0..<8].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard sequence == receiveSequence,
              let message = try? JSONSerialization.jsonObject(with: Data(bytes[8...])) as? [String: Any] else { return nil }
        receiveSequence += 1
        return message
    }
}

/// A handshake that cannot complete. `reason` is a fixed diagnostic token, never peer-supplied text.
struct BleHandshakeError: Error, Equatable {
    let reason: String
}

/// This device's identity, read-only: the production identity key and its signer.
struct BleIdentity {
    let deviceID: String
    let identityKey: () -> String?
    let sign: (Data) -> String?
}

/// Initiator side (the Mac): one instance per connection attempt.
final class BleInitiatorHandshake {
    let linkID: String
    private let local: BleIdentity
    /// The pinned identity key of a trusted device, nil when it is not trusted.
    private let trustedKey: (String) -> String?
    private let privateKey = P256.KeyAgreement.PrivateKey()
    private var ephemeral: String { privateKey.publicKey.x963Representation.base64EncodedString() }

    init(local: BleIdentity, trustedKey: @escaping (String) -> String?, linkID: String = UUID().uuidString.lowercased()) {
        self.local = local
        self.trustedKey = trustedKey
        self.linkID = linkID
    }

    func offer() -> [String: Any] {
        ["k": "ble.offer", "v": BleWire.version, "linkId": linkID, "deviceId": local.deviceID, "publicKey": ephemeral]
    }

    /// ble.confirm and the channel, once the responder proved it is a trusted device.
    func onAnswer(_ answer: [String: Any]) throws -> (peerID: String, confirm: [String: Any], cipher: BleLinkCipher) {
        guard answer["k"] as? String == "ble.answer", answer["v"] as? Int == BleWire.version,
              answer["linkId"] as? String == linkID,
              let remoteID = answer["deviceId"] as? String, UUID(uuidString: remoteID) != nil, remoteID.count == 36,
              let remoteEph = answer["publicKey"] as? String,
              let identityKey = answer["identityKey"] as? String,
              let proof = answer["proof"] as? String,
              let signature = answer["signature"] as? String else { throw BleHandshakeError(reason: "bad_answer") }
        guard let pinned = trustedKey(remoteID) else { throw BleHandshakeError(reason: "not_trusted") }
        guard identityKey == pinned else { throw BleHandshakeError(reason: "identity_mismatch") }
        guard let material = try? ProtocolCrypto.material(privateKey: privateKey, remoteKey: remoteEph, sessionID: linkID) else {
            throw BleHandshakeError(reason: "bad_answer")
        }
        guard ProtocolCrypto.isValid(proof: proof, key: material.key, sessionID: linkID, deviceID: remoteID, identityKey: identityKey) else {
            throw BleHandshakeError(reason: "bad_proof")
        }
        let transcript = BleWire.transcript(linkID: linkID, initiatorID: local.deviceID, responderID: remoteID,
                                            initiatorEph: ephemeral, responderEph: remoteEph)
        guard bleVerifySignature(signature, identityKey: identityKey, data: transcript) else { throw BleHandshakeError(reason: "bad_signature") }
        guard let ownKey = local.identityKey(), let ownSignature = local.sign(transcript) else {
            throw BleHandshakeError(reason: "identity_unavailable")
        }
        let confirm: [String: Any] = [
            "k": "ble.confirm", "linkId": linkID, "deviceId": local.deviceID, "identityKey": ownKey,
            "proof": ProtocolCrypto.proof(key: material.key, sessionID: linkID, deviceID: local.deviceID, identityKey: ownKey),
            "signature": ownSignature,
        ]
        return (remoteID, confirm, BleLinkCipher.forInitiator(key: material.key, linkID: linkID))
    }
}

/// P-256 ECDSA (DER, base64) over `data` with a base64 X9.63 identity key - the production check.
func bleVerifySignature(_ value: String, identityKey: String, data: Data) -> Bool {
    guard let publicData = Data(base64Encoded: identityKey),
          let signatureData = Data(base64Encoded: value),
          let publicKey = try? P256.Signing.PublicKey(x963Representation: publicData),
          let signature = try? P256.Signing.ECDSASignature(derRepresentation: signatureData) else { return false }
    return publicKey.isValidSignature(signature, for: data)
}
