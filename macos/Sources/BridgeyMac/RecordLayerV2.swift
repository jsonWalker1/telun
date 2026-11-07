import CryptoKit
import Foundation

// RECORD LAYER V2 (Security v2 P1) - pure crypto on bytes, no transport. Specification:
// protocol/record-layer-v2.md. TLS 1.3 record protection (RFC 8446 §5.2, §5.3, §7.1, §7.3) on
// CryptoKit: per-direction key and IV from HKDF-Expand-Label, nonce = IV XOR sequence, the header as
// additional data, a strict implicit sequence. Not wired to any transport yet: the traffic secret
// comes from a handshake v2 that still needs human cryptographic review.
// Byte-identical port: android/.../RecordLayerV2.kt (shared vectors: protocol/test-vectors/record-v2.properties).

enum RecordLayerV2 {
    static let version: UInt8 = 2
    static let headerBytes = 7
    static let tagBytes = 16
    static let sessionIdBytes = 16
    static let labelPrefix = "bridgey2 "
    /// Records per direction and channel instance before the session must close (no rekey).
    static let defaultRecordLimit: UInt64 = 1 << 24
    /// Fits the 65,536-byte TCP line limit after framing.
    static let defaultMaxPlaintext = 65_000

    enum Channel: UInt8, CaseIterable {
        case control = 1, input = 2, video = 3, ble = 4

        var label: String {
            switch self {
            case .control: return "ctl"
            case .input: return "input"
            case .video: return "video"
            case .ble: return "ble"
            }
        }
    }

    /// This device's role in the handshake that produced the traffic secret (never its platform).
    enum Role: UInt8 {
        case initiator = 0, responder = 1

        /// The direction of the records this role sends.
        var sendDirection: Direction { self == .initiator ? .initiatorToResponder : .responderToInitiator }
        var receiveDirection: Direction { self == .initiator ? .responderToInitiator : .initiatorToResponder }
    }

    enum Direction: UInt8 {
        case initiatorToResponder = 0, responderToInitiator = 1

        var label: String { self == .initiatorToResponder ? "i2r" : "r2i" }
    }

    enum RecordError: Error, Equatable {
        /// The traffic secret or an instance has the wrong size.
        case invalidInput
        /// The same (channel, instance) was already derived from this traffic secret.
        case instanceReused
        /// A plaintext over the channel's limit (nothing was sealed, no sequence used).
        case tooLarge
        /// The record limit of this direction is reached: the session must close.
        case limitReached
        /// A record that is not the next authentic one. The opener is closed from now on.
        case rejected
        /// The opener failed before; nothing is accepted any more.
        case closed
    }

    /// Instance encodings (protocol/record-layer-v2.md "Channel instance").
    enum Instance {
        static let control = Data([0])

        /// An input/video channel: the opener's role and its strictly increasing counter.
        static func counter(opener: Role, value: UInt64) -> Data {
            Data([opener.rawValue]) + bigEndian(value)
        }

        /// A BLE link: the 16 bytes of its linkId.
        static func bleLink(_ linkId: String) -> Data? { ChannelSecurity.uuidToBytes(linkId) }
    }

    /// RFC 8446 §7.1 HKDF-Expand-Label with Bridgey's own prefix (the prefix is a parameter only so
    /// the RFC 8448 trace can be checked).
    static func expandLabel(_ secret: Data, label: String, context: Data, length: Int, prefix: String = labelPrefix) -> Data {
        let fullLabel = Data((prefix + label).utf8)
        precondition(fullLabel.count <= 255 && context.count <= 255 && length <= 255 * 32)
        var info = Data([UInt8(length >> 8), UInt8(length & 0xff), UInt8(fullLabel.count)])
        info += fullLabel
        info.append(UInt8(context.count))
        info += context
        return HKDF<SHA256>.expand(pseudoRandomKey: SymmetricKey(data: secret), info: info, outputByteCount: length)
            .withUnsafeBytes { Data($0) }
    }

    static func bigEndian(_ value: UInt64) -> Data {
        Data((0..<8).map { UInt8(truncatingIfNeeded: value >> (56 - 8 * UInt64($0))) })
    }
}

/// The write key and IV of one direction of one channel instance.
struct RecordDirectionKeys: Equatable {
    let key: Data
    let iv: Data
}

/// Everything derived from one traffic secret. Hands out each (channel, instance) only once, so no
/// key and nonce pair can repeat when a channel is reopened inside the same session.
final class RecordKeySchedule {
    let sessionId: Data
    private let secret: Data
    private var usedInstances: Set<Data> = []
    private let lock = NSLock()

    init(trafficSecret: Data) throws {
        guard trafficSecret.count == 32 else { throw RecordLayerV2.RecordError.invalidInput }
        secret = trafficSecret
        sessionId = RecordLayerV2.expandLabel(trafficSecret, label: "sid", context: Data(), length: RecordLayerV2.sessionIdBytes)
    }

    /// Key material of one direction; derivation only (tests and vectors). Does not reserve the instance.
    func directionKeys(channel: RecordLayerV2.Channel, instance: Data, direction: RecordLayerV2.Direction) -> RecordDirectionKeys {
        let directionSecret = RecordLayerV2.expandLabel(secret, label: "\(channel.label) \(direction.label)", context: instance, length: 32)
        return RecordDirectionKeys(
            key: RecordLayerV2.expandLabel(directionSecret, label: "key", context: Data(), length: 32),
            iv: RecordLayerV2.expandLabel(directionSecret, label: "iv", context: Data(), length: 12)
        )
    }

    /// The sealer and opener of a new channel instance. Throws `instanceReused` for an instance this
    /// schedule already handed out (in either role).
    func open(
        channel: RecordLayerV2.Channel,
        instance: Data,
        role: RecordLayerV2.Role,
        maxPlaintext: Int = RecordLayerV2.defaultMaxPlaintext,
        recordLimit: UInt64 = RecordLayerV2.defaultRecordLimit
    ) throws -> (sealer: RecordSealer, opener: RecordOpener) {
        guard (1...32).contains(instance.count),
              (0...RecordLayerV2.defaultMaxPlaintext).contains(maxPlaintext),
              (1...RecordLayerV2.defaultRecordLimit).contains(recordLimit) else { throw RecordLayerV2.RecordError.invalidInput }
        let reservation = Data([channel.rawValue]) + instance
        lock.lock()
        let inserted = usedInstances.insert(reservation).inserted
        lock.unlock()
        guard inserted else { throw RecordLayerV2.RecordError.instanceReused }
        let send = role.sendDirection, receive = role.receiveDirection
        return (
            RecordSealer(keys: directionKeys(channel: channel, instance: instance, direction: send), channel: channel,
                         direction: send, sessionId: sessionId, maxPlaintext: maxPlaintext, recordLimit: recordLimit),
            RecordOpener(keys: directionKeys(channel: channel, instance: instance, direction: receive), channel: channel,
                         direction: receive, sessionId: sessionId, maxPlaintext: maxPlaintext, recordLimit: recordLimit)
        )
    }
}

/// Header of a record; `length` is the ciphertext length including the tag.
func recordHeader(channel: RecordLayerV2.Channel, direction: RecordLayerV2.Direction, length: Int) -> Data {
    let n = UInt32(length)
    return Data([RecordLayerV2.version, channel.rawValue, direction.rawValue,
                 UInt8(n >> 24), UInt8((n >> 16) & 0xff), UInt8((n >> 8) & 0xff), UInt8(n & 0xff)])
}

private func recordNonce(iv: Data, sequence: UInt64) -> Data {
    var nonce = [UInt8](iv)
    let sequenceBytes = [UInt8](RecordLayerV2.bigEndian(sequence))
    for i in 0..<8 { nonce[4 + i] ^= sequenceBytes[i] }
    return Data(nonce)
}

/// Seals the records of one direction. The sequence is consumed only by a record that was produced.
final class RecordSealer {
    private let key: SymmetricKey
    private let iv: Data
    private let channel: RecordLayerV2.Channel
    private let direction: RecordLayerV2.Direction
    private let sessionId: Data
    private let maxPlaintext: Int
    private let recordLimit: UInt64
    private var sequence: UInt64 = 0
    private let lock = NSLock()

    fileprivate init(keys: RecordDirectionKeys, channel: RecordLayerV2.Channel, direction: RecordLayerV2.Direction,
                     sessionId: Data, maxPlaintext: Int, recordLimit: UInt64) {
        key = SymmetricKey(data: keys.key)
        iv = keys.iv
        self.channel = channel
        self.direction = direction
        self.sessionId = sessionId
        self.maxPlaintext = maxPlaintext
        self.recordLimit = recordLimit
    }

    var nextSequence: UInt64 {
        lock.lock(); defer { lock.unlock() }
        return sequence
    }

    func seal(_ plaintext: Data) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        guard plaintext.count <= maxPlaintext else { throw RecordLayerV2.RecordError.tooLarge }
        guard sequence < recordLimit else { throw RecordLayerV2.RecordError.limitReached }
        let header = recordHeader(channel: channel, direction: direction, length: plaintext.count + RecordLayerV2.tagBytes)
        let sealed = try AES.GCM.seal(plaintext, using: key, nonce: AES.GCM.Nonce(data: recordNonce(iv: iv, sequence: sequence)),
                                      authenticating: header + sessionId)
        sequence += 1
        return header + sealed.ciphertext + sealed.tag
    }
}

/// Opens the records of one direction, strictly in order. Any failure closes it for good.
final class RecordOpener {
    private let key: SymmetricKey
    private let iv: Data
    private let channel: RecordLayerV2.Channel
    private let direction: RecordLayerV2.Direction
    private let sessionId: Data
    private let maxPlaintext: Int
    private let recordLimit: UInt64
    private var sequence: UInt64 = 0
    private var closed = false
    private let lock = NSLock()

    var isClosed: Bool {
        lock.lock(); defer { lock.unlock() }
        return closed
    }

    fileprivate init(keys: RecordDirectionKeys, channel: RecordLayerV2.Channel, direction: RecordLayerV2.Direction,
                     sessionId: Data, maxPlaintext: Int, recordLimit: UInt64) {
        key = SymmetricKey(data: keys.key)
        iv = keys.iv
        self.channel = channel
        self.direction = direction
        self.sessionId = sessionId
        self.maxPlaintext = maxPlaintext
        self.recordLimit = recordLimit
    }

    func open(_ record: Data) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { throw RecordLayerV2.RecordError.closed }
        guard sequence < recordLimit else {
            closed = true
            throw RecordLayerV2.RecordError.limitReached
        }
        let bytes = [UInt8](record)
        let length = bytes.count >= RecordLayerV2.headerBytes
            ? Int(UInt32(bytes[3]) << 24 | UInt32(bytes[4]) << 16 | UInt32(bytes[5]) << 8 | UInt32(bytes[6])) : -1
        guard bytes.count >= RecordLayerV2.headerBytes + RecordLayerV2.tagBytes,
              bytes[0] == RecordLayerV2.version, bytes[1] == channel.rawValue, bytes[2] == direction.rawValue,
              length == bytes.count - RecordLayerV2.headerBytes, length <= maxPlaintext + RecordLayerV2.tagBytes,
              let nonce = try? AES.GCM.Nonce(data: recordNonce(iv: iv, sequence: sequence)),
              let box = try? AES.GCM.SealedBox(nonce: nonce,
                                               ciphertext: Data(bytes[RecordLayerV2.headerBytes..<(bytes.count - RecordLayerV2.tagBytes)]),
                                               tag: Data(bytes[(bytes.count - RecordLayerV2.tagBytes)...])),
              let plaintext = try? AES.GCM.open(box, using: key, authenticating: Data(bytes[0..<RecordLayerV2.headerBytes]) + sessionId)
        else {
            closed = true
            throw RecordLayerV2.RecordError.rejected
        }
        sequence += 1
        return plaintext
    }
}
