import Foundation

public enum RemoteAddress: Hashable {
    case ipv4([UInt8])   // 4 bytes
    case ipv6([UInt8])   // 16 bytes
    public init?(bytes: [UInt8]) {
        switch bytes.count { case 4: self = .ipv4(bytes); case 16: self = .ipv6(bytes); default: return nil }
    }
}

public struct Endpoint: Hashable {
    public let address: RemoteAddress
    public let port: UInt16
    public init(address: RemoteAddress, port: UInt16) { self.address = address; self.port = port }
}

/// The key under which a source is accounted. An address is **not** an identity: it only groups connections for limiting.
/// IPv4: the full address. IPv6: the full address for a source that completed tls.auth in this run, the /64 prefix otherwise.
struct SourceKey: Hashable {
    let bytes: [UInt8]
    let isPrefix: Bool

    static func make(_ address: RemoteAddress, known: KnownSources) -> SourceKey {
        switch address {
        case .ipv4(let b): return SourceKey(bytes: b, isPrefix: false)
        case .ipv6(let b): return known.isKnown(address) ? SourceKey(bytes: b, isPrefix: false) : SourceKey(bytes: Array(b.prefix(8)), isPrefix: true)
        }
    }
}
