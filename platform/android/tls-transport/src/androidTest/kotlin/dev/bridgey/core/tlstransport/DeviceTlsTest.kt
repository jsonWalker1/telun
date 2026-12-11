package dev.bridgey.core.tlstransport

import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.bridgey.core.tlsauth.AuthOutcome
import dev.bridgey.core.tlsauth.IdentitySigner
import dev.bridgey.core.tlsauth.KnownSources
import dev.bridgey.core.tlsauth.PinDirectory
import dev.bridgey.core.tlsauth.PinnedPeer
import dev.bridgey.core.tlsauth.RevocationView
import dev.bridgey.core.tlsauth.SignInteraction
import dev.bridgey.core.tlsauth.SignOutcome
import dev.bridgey.core.tlsauth.SigningBudget
import dev.bridgey.core.tlsauth.TlsAuthEnvironment
import dev.bridgey.core.tlsauth.TlsAuthLimits
import dev.bridgey.core.tlsauth.TlsAuthenticator
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import java.net.InetAddress
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.Signature
import java.security.spec.ECGenParameterSpec
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLSocket

/**
 * DEVICE TESTS: the real platform Conscrypt TLS provider and the real AndroidKeyStore of the phone that runs them (API 31 or later, because of the exporter).
 * Run with: ./gradlew -p android :core:tls-transport:connectedDebugAndroidTest   (a phone must be connected and unlocked)
 * Nothing here is mocked: PlatformTls is AndroidPlatformTls.
 */
@RunWith(AndroidJUnit4::class)
class DeviceTlsTest {
    private fun keystoreAliases(): List<String> = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.aliases().toList().sorted()

    private fun connect(clientProtocols: Array<String>? = null): Triple<SSLSocket, SSLSocket, Pair<TlsLeafIdentity, TlsLeafIdentity>>? {
        val serverLeaf = TlsLeafIdentityFactory.create(); val clientLeaf = TlsLeafIdentityFactory.create()
        val listener = TlsContextFactory.create(serverLeaf).serverSocketFactory.createServerSocket(0, 1, InetAddress.getLoopbackAddress()) as SSLServerSocket
        var accepted: SSLSocket? = null; var failure: Throwable? = null
        val t = Thread { try { accepted = (listener.accept() as SSLSocket).also { TlsContextFactory.configure(it, true, AndroidPlatformTls); it.soTimeout = 8000; it.startHandshake() } } catch (e: Throwable) { failure = e } }.apply { isDaemon = true; start() }
        val client = TlsContextFactory.create(clientLeaf).socketFactory.createSocket(InetAddress.getLoopbackAddress(), listener.localPort) as SSLSocket
        TlsContextFactory.configure(client, false, AndroidPlatformTls)
        if (clientProtocols != null) client.enabledProtocols = clientProtocols
        client.soTimeout = 8000
        val ok = runCatching { client.startHandshake() }.isSuccess
        t.join(9000)
        val s = accepted
        if (!ok || s == null || failure != null) { runCatching { client.close() }; runCatching { listener.close() }; return null }
        return Triple(s, client, serverLeaf to clientLeaf)
    }

    @Test fun theLeafIdentityIsASoftwareKeyAndTheAndroidKeystoreIsUntouched() {
        val before = keystoreAliases()
        val leaves = (0 until 3).map { TlsLeafIdentityFactory.create() }
        assertEquals("creating leaf identities must not add or remove an AndroidKeyStore alias", before, keystoreAliases())
        val km = leaves[0].keyManagers.filterIsInstance<javax.net.ssl.X509KeyManager>().first()
        val privateKey = km.getPrivateKey(km.getClientAliases("EC", null)!!.first())!!
        val keystoreBacked = runCatching { KeyFactory.getInstance(privateKey.algorithm, "AndroidKeyStore").getKeySpec(privateKey, android.security.keystore.KeyInfo::class.java) }.isSuccess
        assertFalse("the throw-away TLS key must not be an AndroidKeyStore key", keystoreBacked)
        assertEquals(3, leaves.map { it.publicKey.toList() }.toSet().size)
        leaves[0].certificate.verify(leaves[0].certificate.publicKey)
    }

    @Test fun realConscryptNegotiatesTls13WithAnyCertificateAndBothEndsExportTheSameKeyingMaterial() {
        val (server, client, leaves) = connect() ?: return fail("the platform handshake must complete with certificates nobody trusts")
        try {
            assertEquals("TLSv1.3", server.session.protocol); assertEquals("TLSv1.3", client.session.protocol)
            val serverFacts = (SslFacts.extract(server, leaves.first.publicKey, AndroidPlatformTls) as FactsResult.Ok).facts
            val clientFacts = (SslFacts.extract(client, leaves.second.publicKey, AndroidPlatformTls) as FactsResult.Ok).facts
            assertArrayEquals("the exporter is equal on both ends (real Conscrypt)", serverFacts.exporter, clientFacts.exporter)
            assertFalse(serverFacts.exporter.all { it.toInt() == 0 })
            assertArrayEquals(leaves.second.publicKey, serverFacts.peerLeafPublicKey); assertArrayEquals(leaves.first.publicKey, clientFacts.peerLeafPublicKey)
        } finally { client.close(); server.close() }
    }

    @Test fun everyConnectionHasItsOwnExporter() {
        val exporters = (0 until 3).map {
            val (server, client, leaves) = connect() ?: return fail("handshake")
            val e = (SslFacts.extract(client, leaves.second.publicKey, AndroidPlatformTls) as FactsResult.Ok).facts.exporter.toList()
            client.close(); server.close(); e
        }
        assertEquals(3, exporters.toSet().size)
    }

    @Test fun aClientThatOnlyOffersTls12CannotConnect() { assertNull(connect(arrayOf("TLSv1.2"))) }

    private class DeviceSigner : IdentitySigner {
        private val pair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
        override val publicKey: ByteArray = x963(pair.public as java.security.interfaces.ECPublicKey)
        override fun sign(message: ByteArray, interaction: SignInteraction): SignOutcome =
            SignOutcome.Signed(Signature.getInstance("SHA256withECDSA").apply { initSign(pair.private); update(message) }.sign())
    }

    /** ADAPTER CONTRACT TEST (test code only): the Phase A core driven with this adapter's facts and byte streams on the real platform TLS. Not production wiring. */
    @Test fun theCoreAuthenticatesOverTheAdapterOnTheRealPlatformAndAnImpostorIsRefused() {
        for (attempt in listOf("genuine", "impostor")) {
            val (server, client, leaves) = connect() ?: return fail("handshake")
            val clock = SystemMonotonicClock(); val executor = Executors.newScheduledThreadPool(2); val timers = ExecutorTimerPort(executor)
            val limits = TlsAuthLimits(); val mac = DeviceSigner(); val phone = DeviceSigner(); val impostor = DeviceSigner()
            val macPins = PinDirectory { if (it == "phone-0001") PinnedPeer(it, phone.publicKey) else null }
            val phonePins = PinDirectory { if (it == "mac-0001") PinnedPeer(it, mac.publicKey) else null }
            val none = RevocationView { false }
            fun env(id: String, key: ByteArray, pins: PinDirectory) = TlsAuthEnvironment(id, key, pins, none, SigningBudget(limits, clock, KnownSources(limits, clock)), limits, clock)
            val dialerSigner = if (attempt == "genuine") phone else impostor
            var acceptorOutcome: AuthOutcome? = null; var dialerOutcome: AuthOutcome? = null
            val acceptorDone = CountDownLatch(1); val dialerDone = CountDownLatch(1)
            val serverFacts = (SslFacts.extract(server, leaves.first.publicKey, AndroidPlatformTls) as FactsResult.Ok).facts
            val clientFacts = (SslFacts.extract(client, leaves.second.publicKey, AndroidPlatformTls) as FactsResult.Ok).facts
            TlsAuthenticator(env("mac-0001", mac.publicKey, macPins), mac, timers).authenticateAsAcceptor(SslSocketByteStream(server), serverFacts) { acceptorOutcome = it; acceptorDone.countDown() }
            TlsAuthenticator(env("phone-0001", phone.publicKey, phonePins), dialerSigner, timers).authenticateAsDialer(SslSocketByteStream(client), clientFacts, "mac-0001") { dialerOutcome = it; dialerDone.countDown() }
            assertTrue("acceptor $attempt", acceptorDone.await(10, TimeUnit.SECONDS)); 
            if (attempt == "genuine") {
                assertTrue(dialerDone.await(10, TimeUnit.SECONDS))
                assertTrue("${acceptorOutcome}", acceptorOutcome is AuthOutcome.Authenticated); assertTrue("${dialerOutcome}", dialerOutcome is AuthOutcome.Authenticated)
            } else assertTrue("an impostor must be refused silently: $acceptorOutcome", acceptorOutcome is AuthOutcome.ClosedSilently)
            client.close(); server.close(); executor.shutdownNow()
        }
    }
}
