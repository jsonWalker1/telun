package dev.bridgey.core.tlstransport

import android.net.ssl.SSLSockets
import javax.net.ssl.SSLException
import javax.net.ssl.SSLSocket

/** The two Android-only TLS calls, isolated so that the rest runs and is tested on a JVM. The real implementation is exercised only on a device. */
interface PlatformTls {
    /** Throws when tickets cannot be switched off: the connection is then refused, never continued with tickets on. */
    fun disableSessionTickets(socket: SSLSocket)
    /** RFC 5705 / RFC 8446 section 7.5 exporter with no context value, or null when the platform cannot export. */
    fun exportKeyingMaterial(socket: SSLSocket, label: String, length: Int): ByteArray?
}

/** Platform Conscrypt, API 31: `SSLSockets.exportKeyingMaterial`; `setUseSessionTickets` is API 29. */
object AndroidPlatformTls : PlatformTls {
    override fun disableSessionTickets(socket: SSLSocket) {
        if (!SSLSockets.isSupportedSocket(socket)) throw SSLException("this socket type cannot switch session tickets off")
        SSLSockets.setUseSessionTickets(socket, false)
    }

    override fun exportKeyingMaterial(socket: SSLSocket, label: String, length: Int): ByteArray? = try {
        if (SSLSockets.isSupportedSocket(socket)) SSLSockets.exportKeyingMaterial(socket, label, null, length) else null
    } catch (e: Exception) { null }
}
