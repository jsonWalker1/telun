package dev.bridgey.core.tlstransport

import dev.bridgey.core.tlsauth.Endpoint
import dev.bridgey.core.tlsauth.RemoteAddress
import dev.bridgey.core.tlsauth.TlsFacts
import java.math.BigInteger
import java.net.InetSocketAddress
import java.security.interfaces.ECPublicKey
import javax.net.ssl.SSLSocket

sealed interface SslFactsError {
    object NoSession : SslFactsError
    object NotTls13 : SslFactsError
    object ExporterUnavailable : SslFactsError
    data class PeerCertificateCount(val count: Int) : SslFactsError
    object PeerKeyNotP256 : SslFactsError
    object NoRemoteAddress : SslFactsError
}

sealed interface FactsResult {
    class Ok(val facts: TlsFacts) : FactsResult
    class Failed(val error: SslFactsError) : FactsResult
}

/** Reads what the core needs from an established connection. Every doubt is a typed error: the caller closes the connection and never sends application data. */
object SslFacts {
    const val EXPORTER_LABEL = "EXPORTER-telun-auth-v1"   // 32 bytes, no context
    private val p256Order = BigInteger("FFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551", 16)

    /** [label]: the exporter label of the protocol on this connection (tls.auth by default; pair-v1 has its own, pairing-tls.md §2). */
    fun extract(socket: SSLSocket, ownLeafPublicKey: ByteArray, platform: PlatformTls, label: String = EXPORTER_LABEL): FactsResult {
        val session = try { socket.session } catch (e: Exception) { return FactsResult.Failed(SslFactsError.NoSession) }
        if (session.cipherSuite.startsWith("SSL_NULL")) return FactsResult.Failed(SslFactsError.NoSession)
        if (session.protocol != "TLSv1.3") return FactsResult.Failed(SslFactsError.NotTls13)
        val exporter = platform.exportKeyingMaterial(socket, label, 32)
        if (exporter == null || exporter.size != 32) return FactsResult.Failed(SslFactsError.ExporterUnavailable)
        val certificates = try { session.peerCertificates } catch (e: Exception) { emptyArray() }
        if (certificates.size != 1) return FactsResult.Failed(SslFactsError.PeerCertificateCount(certificates.size))
        val key = certificates[0].publicKey as? ECPublicKey
        if (key == null || key.params.order != p256Order || key.params.curve.field.fieldSize != 256) return FactsResult.Failed(SslFactsError.PeerKeyNotP256)
        val remote = socket.remoteSocketAddress as? InetSocketAddress
        val octets = remote?.address?.address
        if (remote == null || octets == null || (octets.size != 4 && octets.size != 16)) return FactsResult.Failed(SslFactsError.NoRemoteAddress)
        return FactsResult.Ok(TlsFacts(exporter, ownLeafPublicKey, x963(key), Endpoint(RemoteAddress.of(octets), remote.port)))
    }
}
