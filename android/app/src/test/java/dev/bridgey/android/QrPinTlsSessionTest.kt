package dev.bridgey.android

import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.util.Base64
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * QR replace against a live TLS session: the real TrustTransactions.commitQrPin wired to the real TlsConnectionRegistry as the coordinator wires
 * it. Every successful pin write (created, refreshed, replaced) ends the Mac's sessions in the same step; a refused write ends nothing.
 */
class QrPinTlsSessionTest {
    private val low = "00000000-0000-4000-8000-000000000001"
    private val mac = "abcdefab-1111-4aaa-8bbb-cccccccccccc"
    private fun pair(): KeyPair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
    private fun x963(p: KeyPair) = AndroidKeystoreIdentityKey.x963(p.public as ECPublicKey)
    private fun b64(b: ByteArray) = Base64.getEncoder().encodeToString(b)
    private val ownKey = x963(pair())
    private val macKey = pair()
    private val otherKey = pair()

    private class Channel(override val peerDeviceId: String, override val peerIdentityKey: ByteArray) : TlsAuthenticatedChannel {
        override val connectionId: ByteArray = ByteArray(0)
        val closes = AtomicInteger()
        override fun send(payload: ByteArray) {}
        override fun setReceiver(handler: (ByteArray) -> Unit) {}
        override fun onClosed(handler: () -> Unit) {}
        override fun close() { closes.incrementAndGet() }
    }
    private class Store : TlsRotationStore {
        override fun markerState(): TlsRotationStore.MarkerState = TlsRotationStore.MarkerState.None
        override fun markRotating(oldPublicKey: ByteArray?): Boolean = true
        override fun clearMarker(): Boolean = true
    }
    private class Effects : QrPinEffects {
        val calls = mutableListOf<String>()
        override fun recorded(result: PinWriteResult) { calls += result.javaClass.simpleName }
        override fun endSessionsOf(deviceId: String) { calls += "end" }
        override fun resetDeviceState(deviceId: String) { calls += "reset" }
    }

    private inner class World {
        val trustPrefs = InMemoryPreferences()
        val ledger = RevocationLedger(InMemoryPreferences(), trustPrefs)
        val trust = AndroidTrustRegistry(trustPrefs, ledger)
        val deviceRegistry = DeviceRegistry(trust)
        var tls: TlsConnectionRegistry? = null
        val transactions = TrustTransactions(deviceRegistry) { tls }
        val lifecycle = TlsIdentityLifecycle({ IdentityRead.Present(ownKey) }, { body -> transactions.underLock { body() } }, Store())
        val registry: TlsConnectionRegistry = TlsConnectionRegistry.create(
            TlsConnectionRegistry.Environment(low, TlsPinDirectory(trust, ledger), TlsRevocationView(ledger), lifecycle, trust::trustGeneration), transactions,
        ).also { tls = it }

        init { assertTrue("the Mac is paired", commit(write(null, macKey))) }

        fun commit(w: QrPhonePinWrite, effects: Effects = Effects()): Boolean = transactions.commitQrPin(w, 10L, effects)
        fun write(expected: KeyPair?, key: KeyPair) = QrPhonePinWrite(mac, expected?.let { b64(x963(it)) }, b64(x963(key)), "Mac", replaces = expected != null)
        fun session(key: KeyPair = macKey): Pair<TlsSession, Channel> {
            val id = registry.beginAttempt(false, null, ownKey) { }.also { registry.markAuthenticating(it) }
            val channel = Channel(mac, x963(key))
            return registry.registerForTest(id, channel)!! to channel
        }
    }

    @Test fun aReplacedPinEndsTheLiveSessionOfTheOldKeyAndResetsTheDevice() {
        val w = World()
        val (session, channel) = w.session()
        assertTrue(session.isUsable)
        val effects = Effects()
        assertTrue(w.commit(w.write(macKey, otherKey), effects))
        assertFalse(session.isUsable)
        assertEquals("the channel is closed by the write, not only refused at the next use", 1, channel.closes.get())
        assertEquals(listOf("Replaced", "end", "reset"), effects.calls)
        assertTrue("the new key can connect", w.session(otherKey).first.isUsable)
    }

    @Test fun aRefreshWithTheSameKeyAlsoEndsTheLiveSession() {
        val w = World()
        val (session, channel) = w.session()
        val effects = Effects()
        assertTrue(w.commit(w.write(macKey, macKey), effects))
        assertFalse(session.isUsable)
        assertEquals(1, channel.closes.get())
        assertEquals("no reset for the same key", listOf("Refreshed", "end"), effects.calls)
        assertTrue("it connects again at once", w.session().first.isUsable)
    }

    @Test fun aRefusedWriteEndsNothing() {
        val w = World()
        val (session, channel) = w.session()
        assertFalse("the expected key is no longer pinned", w.commit(w.write(otherKey, otherKey)))
        assertTrue(session.isUsable)
        assertEquals(0, channel.closes.get())
    }
}
