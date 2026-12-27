import CryptoKit
import Foundation
import Network
import Security
import TelunTlsAuth

@available(macOS 15.0, *)
public enum NetworkTlsFactsError: Error, Equatable {
    case noTlsMetadata
    case notTls13
    case exporterUnavailable
    case earlyDataAccepted
    case peerCertificateCount(Int)
    case peerKeyNotP256
    case noRemoteEndpoint
}

/// Reads what the core needs from an established connection. Every doubt is a typed error: the caller closes the connection and never sends application data.
@available(macOS 15.0, *)
public enum NetworkTlsFacts {
    public static let exporterLabel = "EXPORTER-bridgey-auth-v1"   // 32 bytes, no context (macOS returns nil for an empty context)

    static func negotiatedVersion(of connection: NWConnection) -> UInt16? {
        guard let meta = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else { return nil }
        return sec_protocol_metadata_get_negotiated_tls_protocol_version(meta.securityProtocolMetadata).rawValue
    }

    /// The ALPN protocol both ends agreed on, nil when none was negotiated. The caller requires the one it expects (decisions: shared port,
    /// mandatory ALPN check after the handshake).
    public static func negotiatedProtocol(of connection: NWConnection) -> String? {
        guard let meta = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata,
              let value = sec_protocol_metadata_get_negotiated_protocol(meta.securityProtocolMetadata) else { return nil }
        return String(cString: value)
    }

    /// `label`: the exporter label of the protocol on this connection (tls.auth by default; pair-v1 has its own, pairing-tls.md §2).
    public static func extract(from connection: NWConnection, ownLeafPublicKey: Data, label exporterLabel: String = exporterLabel) -> Result<TlsFacts, NetworkTlsFactsError> {
        guard let meta = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else { return .failure(.noTlsMetadata) }
        let sm = meta.securityProtocolMetadata
        guard sec_protocol_metadata_get_negotiated_tls_protocol_version(sm) == .TLSv13 else { return .failure(.notTls13) }
        if sec_protocol_metadata_get_early_data_accepted(sm) { return .failure(.earlyDataAccepted) }
        let exporter: Data? = exporterLabel.withCString { label in
            sec_protocol_metadata_create_secret(sm, exporterLabel.utf8.count, label, 32).map { Data($0 as DispatchData) }
        }
        guard let exporter, exporter.count == 32 else { return .failure(.exporterUnavailable) }
        var certificates: [SecCertificate] = []
        sec_protocol_metadata_access_peer_certificate_chain(sm) { certificates.append(sec_certificate_copy_ref($0).takeRetainedValue()) }
        guard certificates.count == 1 else { return .failure(.peerCertificateCount(certificates.count)) }
        guard let key = SecCertificateCopyKey(certificates[0]), let attributes = SecKeyCopyAttributes(key) as? [String: Any],
              attributes[kSecAttrKeyType as String] as? String == kSecAttrKeyTypeECSECPrimeRandom as String, attributes[kSecAttrKeySizeInBits as String] as? Int == 256,
              let peerKey = SecKeyCopyExternalRepresentation(key, nil) as Data?, peerKey.count == 65, peerKey.first == 0x04 else { return .failure(.peerKeyNotP256) }
        guard let remote = remoteEndpoint(of: connection) else { return .failure(.noRemoteEndpoint) }
        return .success(TlsFacts(exporter: exporter, ownLeafPublicKey: ownLeafPublicKey, peerLeafPublicKey: peerKey, remote: remote))
    }

    public static func remoteEndpoint(of connection: NWConnection) -> Endpoint? {
        let endpoint = connection.currentPath?.remoteEndpoint ?? connection.endpoint
        guard case let .hostPort(host, port) = endpoint else { return nil }
        let address: RemoteAddress?
        switch host {
        case .ipv4(let a): address = RemoteAddress(bytes: [UInt8](a.rawValue))
        case .ipv6(let a): address = RemoteAddress(bytes: [UInt8](a.rawValue))
        case .name: address = nil
        @unknown default: address = nil
        }
        return address.map { Endpoint(address: $0, port: port.rawValue) }
    }
}
