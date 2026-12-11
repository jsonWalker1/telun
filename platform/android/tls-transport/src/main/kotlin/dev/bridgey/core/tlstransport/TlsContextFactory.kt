package dev.bridgey.core.tlstransport

import java.net.Socket
import java.security.SecureRandom
import java.security.cert.X509Certificate
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLEngine
import javax.net.ssl.SSLSocket
import javax.net.ssl.X509ExtendedTrustManager

/**
 * POLICY (wire.md section 2): the platform accepts ANY certificate. That is safe only because nothing is trusted until tls.auth has proved the device
 * identity with the long-term key over this session's exporter, and because the facts of a connection are checked before it is used.
 */
internal object AcceptAnyCertificate : X509ExtendedTrustManager() {
    override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {}
    override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {}
    override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?, socket: Socket?) {}
    override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?, socket: Socket?) {}
    override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?, engine: SSLEngine?) {}
    override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?, engine: SSLEngine?) {}
    override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
}

/** Builds the TLS context and configures sockets. It does not listen, connect or retry: that is the integration phase. No ALPN: decision D22 is open. */
object TlsContextFactory {
    fun create(leaf: TlsLeafIdentity): SSLContext = SSLContext.getInstance("TLSv1.3").apply {
        init(leaf.keyManagers, arrayOf(AcceptAnyCertificate), SecureRandom())
        // Best effort against resumption in addition to the per-socket switch below; whether it holds on Conscrypt is a device observation, not an assumption.
        serverSessionContext?.apply { sessionCacheSize = 1; sessionTimeout = 1 }
        clientSessionContext?.apply { sessionCacheSize = 1; sessionTimeout = 1 }
    }

    /** TLS 1.3 only, tickets off; the acceptor requires the dialer's (throw-away) certificate. Call before the handshake. */
    fun configure(socket: SSLSocket, server: Boolean, platform: PlatformTls) {
        socket.enabledProtocols = arrayOf("TLSv1.3")
        platform.disableSessionTickets(socket)
        if (server) socket.needClientAuth = true
    }
}
