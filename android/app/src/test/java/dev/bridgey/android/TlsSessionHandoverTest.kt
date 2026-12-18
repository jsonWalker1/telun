package dev.bridgey.android

import dev.bridgey.core.tlsauth.PinDirectory
import dev.bridgey.core.tlsauth.PinnedPeer
import dev.bridgey.core.tlsauth.RevocationView
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CyclicBarrier
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A replaces B on the TLS registry (A ended SUPERSEDED, then B registered, in one drain) and the coordinator must free A's slot before B is identified, or the arbitration
 * refuses B as a duplicate while A, already ended, is still CONNECTED. These tests run the real registry, [TlsSessionEnds], [endOnce] and [PeerSessionManager]; only the
 * session object and the coordinator's own teardown body are stand-ins ([Node] mirrors the two coordinator entry points: the registry sink and `adoptTlsSession`).
 */
class TlsSessionHandoverTest {
    private val low = "00000000-0000-4000-8000-000000000001"      // the local device; the lower id is the preferred initiator
    private val high = "00000000-0000-4000-8000-000000000002"      // the peer
    private val keyHigh = ByteArray(65) { 7 }
    private val ownKey = ByteArray(65) { 5 }

    private class Channel(override val peerDeviceId: String, override val peerIdentityKey: ByteArray) : TlsAuthenticatedChannel {
        override val connectionId: ByteArray = ByteArray(0)
        private var closedHandler: (() -> Unit)? = null
        private var peerHasClosed = false
        private var closeDelivered = false
        override fun setReceiver(handler: (ByteArray) -> Unit) {}
        override fun onClosed(handler: () -> Unit) { closedHandler = handler; deliverClose() }
        private fun deliverClose() { val h = closedHandler; if (peerHasClosed && !closeDelivered && h != null) { closeDelivered = true; h() } }
        override fun send(payload: ByteArray) {}
        override fun close() {}
        fun peerClosed() { peerHasClosed = true; deliverClose() }
    }

    /** What the coordinator's `Session` is to the session manager: an object with a TLS session and a `close` that ends the TLS session. */
    private class FakeSession(val tls: TlsSession) {
        val closes = AtomicInteger()
        fun close() { closes.incrementAndGet(); tls.close() }
    }

    private inner class Node {
        val peers = PeerSessionManager<FakeSession>(low)
        val identified = mutableListOf<PeerIdentifyResult>()
        val reconnects = mutableListOf<Boolean>()
        val teardowns = AtomicInteger()
        val woken = AtomicInteger()
        /** Thrown by the teardown body (after detaching), to test the fallback. */
        @Volatile var failTeardown: Throwable? = null
        /** Thrown by `end` before anything was detached. */
        @Volatile var failBeforeDetach: Throwable? = null
        /** The old behaviour: the registry's end only wakes the session's read loop, which removes it later. */
        @Volatile var legacy = false
        /** Whether the older session was still in the table when the newer one was handed over. */
        @Volatile var olderPresentWhenNewerArrived: Boolean? = null
        private var older: FakeSession? = null
        private val locally = ConcurrentHashMap<Long, Boolean>()

        val ends = TlsSessionEnds(peers, { it.tls }, { session, reason -> end(session, tlsEndReconnects(reason)) }, { woken.incrementAndGet() })

        /** The coordinator's `endSession`: detach once, tear down, close even if the teardown fails. */
        fun end(session: FakeSession, reconnect: Boolean) {
            failBeforeDetach?.let { throw it }
            endOnce(peers, session, close = session::close) {
                teardowns.incrementAndGet()
                reconnects += reconnect
                failTeardown?.let { throw it }
                session.close()
            }
        }

        private val sink = object : TlsSessionSink {
            override fun sessionRegistered(session: TlsSession) {
                val s = FakeSession(session)
                olderPresentWhenNewerArrived = older?.let { peers.contains(it) }
                older = older ?: s
                val initiatedLocally = locally.getValue(session.id.value)
                peers.addPending(s, initiatedLocally, if (initiatedLocally) high else null)
                val outcome = peers.identify(s, high)
                synchronized(identified) { identified += outcome.result }
                if (outcome.result == PeerIdentifyResult.IDENTIFIED) peers.markConnected(s) else { peers.remove(s); s.close() }
                created += s
            }
            override fun sessionEnded(session: TlsSession, reason: TlsEnd) {
                if (legacy) { woken.incrementAndGet(); return }
                ends.ended(session, reason)
            }
        }
        val created = mutableListOf<FakeSession>()

        private val pins = object : PinDirectory { override fun pinnedPeer(deviceId: String): PinnedPeer? = if (deviceId == high) PinnedPeer(high, keyHigh) else null }
        private val revocations = object : RevocationView { override fun isRevocationPending(deviceId: String) = false }
        private val lifecycle = TlsIdentityLifecycle({ IdentityRead.Present(ownKey) }, { it() }, null)
        val registry: TlsConnectionRegistry = TlsConnectionRegistry.createForTest(
            TlsConnectionRegistry.Environment(low, pins, revocations, lifecycle, { 1L }), transaction = { it() },
        ).also { it.sink = sink }

        /** Authenticates one connection with the peer; returns its session as the coordinator sees it (null when the sink never created one), and its channel. */
        fun connect(initiatedLocally: Boolean): Pair<FakeSession?, Channel> {
            val id = registry.beginAttempt(initiatedLocally, null, ownKey) { }
            registry.markAuthenticating(id)
            locally[id.value] = initiatedLocally
            val channel = Channel(high, keyHigh)
            val before = created.size
            registry.registerForTest(id, channel)
            return created.getOrNull(before) to channel
        }
    }

    // The bug: A superseded, B registered right after.

    @Test fun aSupersededSessionIsOutOfTheTableBeforeTheNewOneIsIdentified() {
        val node = Node()
        val (a, _) = node.connect(initiatedLocally = false)       // the non-preferred initiator registered first
        val (b, _) = node.connect(initiatedLocally = true)        // `low` is local: the locally initiated connection replaces it
        assertEquals(listOf(PeerIdentifyResult.IDENTIFIED, PeerIdentifyResult.IDENTIFIED), node.identified)
        assertEquals("A was already out of the table when B arrived", false, node.olderPresentWhenNewerArrived)
        assertSame(b, node.peers.connectedSession(high))
        assertFalse(node.peers.contains(a!!))
        assertEquals(PeerSessionPhase.CONNECTED, node.peers.phase(b!!))
        assertEquals(1, node.teardowns.get())
        assertEquals("a superseded session is no outage: no reconnect", listOf(false), node.reconnects)
        assertEquals(0, node.woken.get())
    }

    @Test fun withoutTheSynchronousEndTheNewSessionIsRefusedAsADuplicate() {
        val node = Node().also { it.legacy = true }                // what the code did: only wake the read loop
        val (a, _) = node.connect(initiatedLocally = false)
        val (b, _) = node.connect(initiatedLocally = true)
        assertEquals(listOf(PeerIdentifyResult.IDENTIFIED, PeerIdentifyResult.REJECTED_DUPLICATE), node.identified)
        assertSame("A still holds the slot", a, node.peers.connectedSession(high))
        assertFalse(node.peers.contains(b!!))
    }

    // Late callbacks and duplicate ends

    @Test fun aLateEndOfTheOlderSessionDoesNotTouchTheNewerOne() {
        val node = Node()
        val (a, _) = node.connect(initiatedLocally = false)
        val (b, _) = node.connect(initiatedLocally = true)
        // The read loop of A finishes after B was adopted, and the registry reports A again.
        node.end(a!!, reconnect = true)
        node.ends.ended(a.tls, TlsEnd.PEER_CLOSED)
        assertSame(b, node.peers.connectedSession(high))
        assertEquals(PeerSessionPhase.CONNECTED, node.peers.phase(b!!))
        assertEquals("the teardown ran once, for A", 1, node.teardowns.get())
        assertEquals("B was never closed", 0, b.closes.get())
        assertEquals(listOf(false), node.reconnects)
    }

    @Test fun concurrentEndsOfOneSessionRunTheTeardownOnce() {
        repeat(200) { i ->
            val node = Node()
            val (a, _) = node.connect(initiatedLocally = false)
            val barrier = CyclicBarrier(8)
            val threads = List(8) { n -> Thread { barrier.await(); if (n % 2 == 0) node.end(a!!, true) else node.ends.ended(a!!.tls, TlsEnd.PEER_CLOSED) } }
            threads.forEach { it.start() }; threads.forEach { it.join(10_000) }
            assertEquals("iteration $i", 1, node.teardowns.get())
            assertFalse(node.peers.contains(a!!))
        }
    }

    // Ordinary failures keep their behaviour

    @Test fun aPeerThatClosesTheConnectionIsAnOutageAndReconnects() {
        val node = Node()
        val (a, channel) = node.connect(initiatedLocally = false)
        channel.peerClosed()
        assertFalse(node.peers.contains(a!!))
        assertNull(node.peers.connectedSession(high))
        assertEquals(1, node.teardowns.get())
        assertEquals(listOf(true), node.reconnects)
    }

    @Test fun onlyReplacedOrAbortedEndsSkipTheReconnect() {
        val noReconnect = setOf(TlsEnd.DUPLICATE, TlsEnd.SUPERSEDED, TlsEnd.ABORTED)
        TlsEnd.entries.forEach { assertEquals(it.name, it !in noReconnect, tlsEndReconnects(it)) }
    }

    /** Hardware 2026-12-18: the phone closes its TLS sessions itself when the Wi-Fi goes (LOCAL_CLOSE, closeReason NETWORK_LOST); that is an outage and reconnects. */
    @Test fun aSessionTheLocalSideClosedWhileStillInTheTableIsAnOutageThatReconnects() {
        val node = Node()
        val (a, _) = node.connect(initiatedLocally = false)
        a!!.close()                                                // the network handler closes the TLS session, the session is still in the table
        assertFalse(node.peers.contains(a))
        assertEquals(1, node.teardowns.get())
        assertEquals(listOf(true), node.reconnects)
    }

    // A failing teardown never leaves a connection or a slot behind

    @Test fun aTeardownThatFailsAfterDetachingStillClosesTheSessionAndTheNewOneIsAdopted() {
        val node = Node().also { it.failTeardown = IllegalStateException("cleanup failed") }
        val (a, _) = node.connect(initiatedLocally = false)
        val (b, _) = node.connect(initiatedLocally = true)         // the registry contains the sink's exception and goes on
        assertFalse(node.peers.contains(a!!))
        assertTrue("A was closed by the fallback", a.closes.get() >= 1)
        assertEquals(1, node.woken.get())
        assertEquals(listOf(PeerIdentifyResult.IDENTIFIED, PeerIdentifyResult.IDENTIFIED), node.identified)
        assertSame(b, node.peers.connectedSession(high))
    }

    @Test fun anEndThatFailsBeforeDetachingHandsTheSessionToItsReadLoop() {
        val node = Node().also { it.failBeforeDetach = IllegalStateException("could not even start") }
        val (a, channel) = node.connect(initiatedLocally = false)
        channel.peerClosed()
        assertEquals("the read loop is woken to end it the usual way", 1, node.woken.get())
        assertTrue("it is still in the table until the read loop ends it", node.peers.contains(a!!))
        node.failBeforeDetach = null
        node.end(a, reconnect = true)                              // what the woken read loop does
        assertFalse(node.peers.contains(a))
        assertEquals(1, node.teardowns.get())
    }

    // PeerSessionManager.detach: the claim

    private class Plain

    @Test fun detachTakesASessionOnceAndLeavesTheNewerOneOfTheSameDevice() {
        val peers = PeerSessionManager<Plain>(low)
        val older = Plain(); val newer = Plain()
        peers.addPending(older, false, null)
        assertEquals(PeerIdentifyResult.IDENTIFIED, peers.identify(older, high).result)
        peers.markConnected(older)
        val detached = peers.detach(older)!!
        assertEquals(high, detached.deviceId); assertEquals(high, detached.identifiedDeviceId); assertTrue(detached.wasConnected)
        assertNull("the second ender finds it gone", peers.detach(older))
        peers.addPending(newer, false, null)
        assertEquals(PeerIdentifyResult.IDENTIFIED, peers.identify(newer, high).result)
        peers.markConnected(newer)
        assertNull("a late end of the older session", peers.detach(older))
        assertSame(newer, peers.connectedSession(high))
    }

    @Test fun detachOfAPendingDialReportsItsTargetAndNoIdentity() {
        val peers = PeerSessionManager<Plain>(low)
        val dial = Plain(); val anonymous = Plain()
        peers.addPending(dial, true, high)
        peers.addPending(anonymous, false, null)
        val d = peers.detach(dial)!!
        assertEquals(high, d.deviceId); assertNull(d.identifiedDeviceId); assertFalse(d.wasConnected)
        val x = peers.detach(anonymous)!!                          // present, though it has no device yet
        assertNull(x.deviceId); assertNull(x.identifiedDeviceId)
        assertNull(peers.detach(anonymous))
    }
}
