package dev.bridgey.core.tlstransport

import java.io.File
import java.net.InetAddress
import java.net.Socket
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLSocket

/** JVM TEST DOUBLE of the two Android-only platform calls. The exporter returned here is a constant: it proves the plumbing, NOT exporter equality (device test). */
class FakePlatformTls(val exporter: ByteArray? = ByteArray(32) { (it + 1).toByte() }) : PlatformTls {
    var ticketsDisabledOn = 0
    override fun disableSessionTickets(socket: SSLSocket) { ticketsDisabledOn++ }
    override fun exportKeyingMaterial(socket: SSLSocket, label: String, length: Int): ByteArray? = exporter?.copyOf(length)
}

/** A real loopback TLS connection over the JDK provider (the host JVM, not Conscrypt). */
class TlsPair(val server: SSLSocket, val client: SSLSocket, val serverLeaf: TlsLeafIdentity, val clientLeaf: TlsLeafIdentity, private val listener: SSLServerSocket) : AutoCloseable {
    override fun close() { runCatching { client.close() }; runCatching { server.close() }; runCatching { listener.close() } }

    companion object {
        /** Returns null when the handshake does not complete (a refusal). */
        fun connect(platform: PlatformTls = FakePlatformTls(), clientProtocols: Array<String>? = null, clientLeaf: TlsLeafIdentity? = null, serverLeaf: TlsLeafIdentity = TlsLeafIdentityFactory.create()): TlsPair? {
            val cLeaf = clientLeaf ?: TlsLeafIdentityFactory.create()
            val listener = TlsContextFactory.create(serverLeaf).serverSocketFactory.createServerSocket(0, 1, InetAddress.getLoopbackAddress()) as SSLServerSocket
            var accepted: SSLSocket? = null; var serverError: Throwable? = null
            val serverThread = Thread {
                try { accepted = (listener.accept() as SSLSocket).also { TlsContextFactory.configure(it, server = true, platform = platform); it.soTimeout = 5000; it.startHandshake() } } catch (t: Throwable) { serverError = t }
            }.apply { isDaemon = true; start() }
            val client = TlsContextFactory.create(cLeaf).socketFactory.createSocket(InetAddress.getLoopbackAddress(), listener.localPort) as SSLSocket
            TlsContextFactory.configure(client, server = false, platform = platform)
            if (clientProtocols != null) client.enabledProtocols = clientProtocols
            client.soTimeout = 5000
            val ok = runCatching { client.startHandshake() }.isSuccess
            serverThread.join(6000)
            val s = accepted
            if (!ok || s == null || serverError != null) { runCatching { client.close() }; runCatching { listener.close() }; return null }
            return TlsPair(s, client, serverLeaf, cLeaf, listener)
        }
    }
}

fun repositoryFile(relative: String): File {
    var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
    while (dir != null) { val f = File(dir, relative); if (f.exists()) return f; dir = dir.parentFile }
    error("repository file not found: $relative")
}

fun Socket.isUsable() = !isClosed && isConnected
