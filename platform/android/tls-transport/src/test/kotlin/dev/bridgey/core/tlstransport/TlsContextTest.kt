package dev.bridgey.core.tlstransport

import dev.bridgey.core.tlsauth.TlsFacts
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** Real TLS 1.3 over loopback with the JDK provider. The Android-only calls (tickets, exporter) are the FakePlatformTls double: exporter equality and ticket behaviour are device tests. */
class TlsContextTest {
    @Test fun mutualTls13HandshakeWithThrowAwayCertificatesAndAcceptAnyVerifyPolicy() {
        TlsPair.connect()!!.use { pair ->
            assertEquals("TLSv1.3", pair.server.session.protocol); assertEquals("TLSv1.3", pair.client.session.protocol)
            assertEquals(1, pair.server.session.peerCertificates.size); assertEquals(1, pair.client.session.peerCertificates.size)
        }
    }

    @Test fun socketsAreLimitedToTls13AndTicketsAreSwitchedOff() {
        val platform = FakePlatformTls()
        TlsPair.connect(platform)!!.use { pair ->
            assertArrayEquals(arrayOf("TLSv1.3"), pair.client.enabledProtocols); assertArrayEquals(arrayOf("TLSv1.3"), pair.server.enabledProtocols)
            assertEquals("tickets are switched off on both sockets", 2, platform.ticketsDisabledOn)
            assertTrue("the acceptor asks the dialer for its certificate", pair.server.needClientAuth)
        }
    }

    @Test fun aClientThatOnlyOffersTls12CannotConnect() { assertNull(TlsPair.connect(clientProtocols = arrayOf("TLSv1.2"))) }

    @Test fun aDialerWithoutACertificateIsRefused() {
        // A context whose key managers are empty cannot present a certificate: the acceptor requires one.
        val serverLeaf = TlsLeafIdentityFactory.create()
        val listener = TlsContextFactory.create(serverLeaf).serverSocketFactory.createServerSocket(0) as javax.net.ssl.SSLServerSocket
        val result = java.util.concurrent.atomic.AtomicBoolean(true)
        val t = Thread { runCatching { val s = listener.accept() as javax.net.ssl.SSLSocket; TlsContextFactory.configure(s, true, FakePlatformTls()); s.soTimeout = 3000; s.startHandshake(); s.inputStream.read() }.onFailure { result.set(false) } }.apply { isDaemon = true; start() }
        val anonymous = javax.net.ssl.SSLContext.getInstance("TLSv1.3").apply { init(null, arrayOf(AcceptAnyCertificate), java.security.SecureRandom()) }
        val client = anonymous.socketFactory.createSocket(java.net.InetAddress.getLoopbackAddress(), listener.localPort) as javax.net.ssl.SSLSocket
        client.enabledProtocols = arrayOf("TLSv1.3"); client.soTimeout = 3000
        val clientRefused = runCatching { client.startHandshake(); client.inputStream.read() }.isFailure
        t.join(4000); client.close(); listener.close()
        assertTrue("the connection must not carry data without a client certificate", clientRefused || !result.get())
    }

    @Test fun factsCarryBothLeafKeysTheRemoteEndpointAndTheExporter() {
        val platform = FakePlatformTls()
        TlsPair.connect(platform)!!.use { pair ->
            val serverFacts = (SslFacts.extract(pair.server, pair.serverLeaf.publicKey, platform) as FactsResult.Ok).facts
            val clientFacts = (SslFacts.extract(pair.client, pair.clientLeaf.publicKey, platform) as FactsResult.Ok).facts
            assertArrayEquals("the acceptor sees the dialer's leaf key", pair.clientLeaf.publicKey, serverFacts.peerLeafPublicKey)
            assertArrayEquals("the dialer sees the acceptor's leaf key", pair.serverLeaf.publicKey, clientFacts.peerLeafPublicKey)
            assertArrayEquals(pair.serverLeaf.publicKey, serverFacts.ownLeafPublicKey)
            assertEquals(pair.server.localPort, clientFacts.remote.port); assertEquals(pair.client.localPort, serverFacts.remote.port)
            assertEquals(32, serverFacts.exporter.size)
        }
    }

    @Test fun factsFailClosedWithATypedError() {
        TlsPair.connect()!!.use { pair ->
            val none = FakePlatformTls(exporter = null)
            assertEquals(SslFactsError.ExporterUnavailable, (SslFacts.extract(pair.client, pair.clientLeaf.publicKey, none) as FactsResult.Failed).error)
            val sizeless = object : PlatformTls { override fun disableSessionTickets(socket: javax.net.ssl.SSLSocket) {}; override fun exportKeyingMaterial(socket: javax.net.ssl.SSLSocket, label: String, length: Int) = ByteArray(16) }
            assertEquals(SslFactsError.ExporterUnavailable, (SslFacts.extract(pair.client, pair.clientLeaf.publicKey, sizeless) as FactsResult.Failed).error)
        }
        // a socket that has not shaken hands has no session
        val raw = TlsContextFactory.create(TlsLeafIdentityFactory.create()).socketFactory.createSocket() as javax.net.ssl.SSLSocket
        val result = SslFacts.extract(raw, ByteArray(65), FakePlatformTls())
        assertTrue(result is FactsResult.Failed); raw.close()
    }

    @Test fun theExporterLabelIsTheOneOfTheSpecification() { assertEquals("EXPORTER-telun-auth-v1", SslFacts.EXPORTER_LABEL) }
}
