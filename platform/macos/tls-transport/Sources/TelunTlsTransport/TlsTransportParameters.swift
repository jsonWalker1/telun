import Foundation
import Network
import Security

/// Network.framework parameters for one TLS 1.3 connection that authenticates with a throw-away leaf identity.
/// POLICY (wire.md section 2): the platform accepts ANY certificate. That is safe only because nothing is trusted until tls.auth has proved the
/// device identity with the long-term key over this session's exporter, and because the adapter refuses connections whose facts are not usable.
/// `alpn`: the application protocols offered (dialer) or accepted (listener). ALPN is NOT enforcement: a Conscrypt acceptor completes a
/// handshake without a protocol when nothing matches, so the caller must require the expected `negotiatedProtocol` after the handshake.
/// This builds parameters; it does not listen and does not dial.
@available(macOS 15.0, *)
public enum TlsTransportParameters {
    public static func make(identity: TlsLeafIdentity, queue: DispatchQueue, alpn: [String] = [], connectTimeoutSeconds: Int? = nil) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv13)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv13)
        sec_protocol_options_set_tls_tickets_enabled(options, false)        // no session tickets: every connection is a full handshake with its own exporter
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        if let local = sec_identity_create(identity.secIdentity) { sec_protocol_options_set_local_identity(options, local) }
        sec_protocol_options_set_peer_authentication_required(options, true)  // the acceptor asks the dialer for its (throw-away) certificate too
        sec_protocol_options_set_verify_block(options, { _, _, complete in complete(true) }, queue)
        for proto in alpn { sec_protocol_options_add_tls_application_protocol(options, proto) }
        let tcp = NWProtocolTCP.Options()
        if let connectTimeoutSeconds { tcp.connectionTimeout = connectTimeoutSeconds }   // a dial never hangs on an unreachable route
        return NWParameters(tls: tls, tcp: tcp)
    }
}
