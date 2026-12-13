import CryptoKit
import Foundation

// wire.md draft 2: frames and the signed context. Strict decoding; surplus bytes are returned, never swallowed.

enum Role: String { case dialer, acceptor }

struct Hello: Equatable {
    let version: UInt8
    let dialerID: String
    let acceptorID: String
}

enum TlsAuthFrame: Equatable {
    case hello(Hello)
    case authAcceptor(signature: Data)
    case authDialer(signature: Data)
    case ok
}

enum FrameDecodeError: Error, Equatable { case oversize, truncated, malformed, unknownType }

enum TlsAuthCodec {
    static let maxIdentifierBytes = 128
    static let maxSignatureBytes = 80

    private static func put16(_ n: Int) -> Data { Data([UInt8(n >> 8), UInt8(n & 0xFF)]) }
    private static func identifierIsValid(_ bytes: Data) -> Bool {
        !bytes.isEmpty && bytes.count <= maxIdentifierBytes && bytes.allSatisfy { $0 >= 0x21 && $0 <= 0x7E }
    }

    static func encode(_ frame: TlsAuthFrame) -> Data {
        let type: UInt8, body: Data
        switch frame {
        case .hello(let h):
            type = 1
            let d = Data(h.dialerID.utf8), a = Data(h.acceptorID.utf8)
            body = Data([h.version]) + put16(d.count) + d + put16(a.count) + a
        case .authAcceptor(let s): type = 2; body = s
        case .authDialer(let s): type = 3; body = s
        case .ok: type = 4; body = Data()
        }
        let length = UInt32(body.count + 1)
        return Data([UInt8(length >> 24), UInt8((length >> 16) & 0xFF), UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF), type]) + body
    }

    /// nil = more bytes needed (the buffer is untouched). On success the frame is removed from the front of `buffer` and everything behind it stays.
    static func decode(_ buffer: inout Data, cap: Int) throws -> TlsAuthFrame? {
        guard buffer.count >= 4 else { return nil }
        let base = buffer.startIndex
        let length = Int(buffer[base]) << 24 | Int(buffer[base + 1]) << 16 | Int(buffer[base + 2]) << 8 | Int(buffer[base + 3])
        if length == 0 { throw FrameDecodeError.malformed }
        if length - 1 > cap { throw FrameDecodeError.oversize }
        if buffer.count >= 5 { guard (1...4).contains(buffer[base + 4]) else { throw FrameDecodeError.unknownType } }
        guard buffer.count >= 4 + length else { return nil }
        let type = buffer[base + 4]
        let body = Data(buffer[(base + 5)..<(base + 4 + length)])
        let frame: TlsAuthFrame
        switch type {
        case 1: frame = .hello(try decodeHello(body))
        case 2, 3:
            guard (1...maxSignatureBytes).contains(body.count) else { throw FrameDecodeError.malformed }
            frame = type == 2 ? .authAcceptor(signature: body) : .authDialer(signature: body)
        default:
            guard body.isEmpty else { throw FrameDecodeError.malformed }
            frame = .ok
        }
        buffer = Data(buffer.dropFirst(4 + length))
        return frame
    }

    private static func decodeHello(_ body: Data) throws -> Hello {
        var cursor = 0
        func take(_ n: Int) throws -> Data {
            guard n >= 0, body.count - cursor >= n else { throw FrameDecodeError.malformed }
            defer { cursor += n }
            return body.dropFirst(cursor).prefix(n)
        }
        let version = try take(1)[body.startIndex]
        func identifier() throws -> String {
            let lenBytes = try take(2)
            let n = Int(lenBytes[lenBytes.startIndex]) << 8 | Int(lenBytes[lenBytes.startIndex + 1])
            let bytes = try take(n)
            guard identifierIsValid(bytes) else { throw FrameDecodeError.malformed }
            return String(decoding: bytes, as: UTF8.self)
        }
        let dialer = try identifier(), acceptor = try identifier()
        guard cursor == body.count else { throw FrameDecodeError.malformed }
        return Hello(version: version, dialerID: dialer, acceptorID: acceptor)
    }
}

/// wire.md section 5. The bytes are identical to docs/architecture/security/tls13/vectors/tls-auth-v3.json.
enum TlsAuthContext {
    private static func L(_ d: Data) -> Data {
        let n = UInt32(d.count)
        return Data([UInt8(n >> 24), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)]) + d
    }
    private static func H(_ d: Data) -> Data { Data(SHA256.hash(data: d)) }

    static func bytes(role: Role, version: UInt8, purpose: UInt8, dialerID: String, acceptorID: String, dialerLeaf: Data, acceptorLeaf: Data,
                      dialerIdentity: Data, acceptorIdentity: Data, exporter: Data) -> Data {
        let head: Data = L(Data("telun-tls-auth-v1".utf8)) + L(Data([version])) + L(Data([purpose])) + L(Data(role.rawValue.utf8))
            + L(Data(dialerID.utf8)) + L(Data(acceptorID.utf8))
        let keys: Data = L(H(dialerLeaf)) + L(H(acceptorLeaf)) + L(H(dialerIdentity)) + L(H(acceptorIdentity))
        return head + keys + L(exporter)
    }
}

/// ECDSA P-256 / SHA-256 over DER signatures. Invalid keys or signatures verify as false.
enum P256Verifier {
    static func verify(publicKey: Data, message: Data, derSignature: Data) -> Bool {
        guard let key = try? P256.Signing.PublicKey(x963Representation: publicKey),
              let signature = try? P256.Signing.ECDSASignature(derRepresentation: derSignature) else { return false }
        return key.isValidSignature(signature, for: message)
    }
}
