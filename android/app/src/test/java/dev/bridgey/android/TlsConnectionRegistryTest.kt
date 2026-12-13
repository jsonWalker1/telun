package dev.bridgey.android

import dev.bridgey.core.tlsauth.PinDirectory
import dev.bridgey.core.tlsauth.PinnedPeer
import dev.bridgey.core.tlsauth.RevocationView
import java.security.KeyPairGenerator
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.util.Base64
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.CyclicBarrier
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * S1-S5 of the TLS connection lifecycle (twin of TlsConnectionRegistryTests.swift). Interleavings are deterministic: the competing action is placed before the registration
 * transaction, inside a trust read, or - for the real locks - behind latches and a thread-state check (a thread blocked on the trust monitor), never behind a sleep.
 */
class TlsConnectionRegistryTest {
    private val low = "00000000-0000-4000-8000-000000000001"      // the lower deviceId: the preferred initiator
    private val high = "00000000-0000-4000-8000-000000000002"
    private val keyHigh = ByteArray(65) { 7 }
    private val keyLow = ByteArray(65) { 9 }
    private val ownKey = ByteArray(65) { 5 }

    private class Pins : PinDirectory {
        val peers = ConcurrentHashMap<String, PinnedPeer>()
        override fun pinnedPeer(deviceId: String): PinnedPeer? = peers[deviceId]
    }
    private class Revocations : RevocationView {
        val pending: MutableSet<String> = ConcurrentHashMap.newKeySet()
        @Volatile var onRead: (() -> Unit)? = null
        override fun isRevocationPending(deviceId: String): Boolean { onRead?.invoke(); return deviceId in pending }
    }
    private class Channel(override val peerDeviceId: String, override val peerIdentityKey: ByteArray) : TlsAuthenticatedChannel {
        override val connectionId: ByteArray = ByteArray(0)
        val sent = mutableListOf<ByteArray>()
        val closes = AtomicInteger()
        @Volatile var onSend: (() -> Unit)? = null
        private var receiver: ((ByteArray) -> Unit)? = null
        // The semantics of the real SecureChannel since C2.2: a close that happened before the handler was installed is replayed, exactly once.
        private var closedHandler: (() -> Unit)? = null
        private var peerHasClosed = false
        private var closeDelivered = false
        override fun setReceiver(handler: (ByteArray) -> Unit) { receiver = handler }
        override fun onClosed(handler: () -> Unit) { closedHandler = handler; deliverClose() }
        private fun deliverClose() { val h = closedHandler; if (peerHasClosed && !closeDelivered && h != null) { closeDelivered = true; h() } }
        override fun send(payload: ByteArray) { synchronized(sent) { sent += payload }; onSend?.invoke() }
        override fun close() { closes.incrementAndGet() }
        fun receive(bytes: ByteArray) { receiver?.invoke(bytes) }
        fun peerClosed() { peerHasClosed = true; deliverClose() }
        val sentCount get() = synchronized(sent) { sent.size }
    }
    private class Sink : TlsSessionSink {
        val registered = mutableListOf<TlsAttemptId>()
        val ended = mutableListOf<Pair<TlsAttemptId, TlsEnd>>()
        override fun sessionRegistered(session: TlsSession) { synchronized(registered) { registered += session.id } }
        override fun sessionEnded(session: TlsSession, reason: TlsEnd) { synchronized(ended) { ended += session.id to reason } }
    }

    @Volatile private var identity: ByteArray? = ownKey
    @Volatile private var generation = 1L
    private lateinit var lifecycle: TlsIdentityLifecycle
    private val cancels = mutableListOf<String?>()

    private fun registry(local: String, pins: PinDirectory, revocations: RevocationView, sink: Sink = Sink(), transaction: (() -> Unit) -> Unit = { it() }): TlsConnectionRegistry {
        identity = ownKey
        generation = 1L
        lifecycle = TlsIdentityLifecycle({ identity?.let { IdentityRead.Present(it) } ?: IdentityRead.Absent }, { it() }, null)
        return TlsConnectionRegistry.createForTest(TlsConnectionRegistry.Environment(local, pins, revocations, lifecycle, { generation }), transaction = transaction).also { it.sink = sink }
    }

    private fun begin(registry: TlsConnectionRegistry, locally: Boolean, expected: String? = null): TlsAttemptId {
        val id = registry.beginAttempt(locally, expected, ownKey) { synchronized(cancels) { cancels += it } }
        assertTrue(registry.markAuthenticating(id))
        return id
    }

    private fun pin(pins: Pins, peer: String, key: ByteArray) { pins.peers[peer] = PinnedPeer(peer, key) }

    // S1 forget versus registration

    @Test fun aRegistrationWhoseTrustHoldsBecomesUsable() {
        val pins = Pins(); val sink = Sink(); pin(pins, high, keyHigh)
        val registry = registry(low, pins, Revocations(), sink)
        val id = begin(registry, true, high)
        val channel = Channel(high, keyHigh)
        val session = registry.registerForTest(id, channel)!!
        assertEquals(TlsAttemptState.Authenticated, registry.state(id))
        assertTrue(session.send(byteArrayOf(1)))
        assertEquals(1, channel.sentCount)
        assertEquals(listOf(id), sink.registered)
    }

    @Test fun forgetBeforeRegistrationRejectsAndClosesTheChannelOnce() {
        val pins = Pins(); val sink = Sink(); pin(pins, high, keyHigh)
        val registry = registry(low, pins, Revocations(), sink)
        val id = begin(registry, false)
        pins.peers.remove(high)                                  // the authentication succeeded, then the user forgot the peer
        val channel = Channel(high, keyHigh)
        assertNull(registry.registerForTest(id, channel))
        assertEquals(TlsAttemptState.Rejected(TlsEnd.NO_PIN), registry.state(id))
        assertEquals(1, channel.closes.get())
        assertTrue("nothing was published", sink.registered.isEmpty())
    }

    @Test fun forgetThatStartsWhileRegistrationIsWaitingRejectsIt() {
        val pins = Pins(); val sink = Sink(); pin(pins, high, keyHigh)
        val registry = registry(low, pins, Revocations(), sink) { body -> pins.peers.remove(high); body() }
        val id = begin(registry, false)
        val channel = Channel(high, keyHigh)
        assertNull(registry.registerForTest(id, channel))
        assertEquals(1, channel.closes.get())
        assertTrue(sink.registered.isEmpty())
    }

    @Test fun aPendingRevocationRejectsTheRegistration() {
        val pins = Pins(); val revocations = Revocations(); pin(pins, high, keyHigh); revocations.pending += high
        val registry = registry(low, pins, revocations)
        val id = begin(registry, false)
        val channel = Channel(high, keyHigh)
        assertNull(registry.registerForTest(id, channel))
        assertEquals(TlsAttemptState.Rejected(TlsEnd.REVOKED), registry.state(id))
        assertEquals(1, channel.closes.get())
    }

    /** The Forget happens INSIDE the validation (the revocation read triggers it). Because the pin is read last, the registration still sees it. */
    @Test fun aForgetDuringValidationIsSeenByTheLastRead() {
        val pins = Pins(); val revocations = Revocations(); pin(pins, high, keyHigh)
        revocations.onRead = { pins.peers.remove(high) }
        val registry = registry(low, pins, revocations)
        val id = begin(registry, false)
        assertNull(registry.registerForTest(id, Channel(high, keyHigh)))
        assertEquals(TlsAttemptState.Rejected(TlsEnd.NO_PIN), registry.state(id))
    }

    @Test fun aChangedPinRejectsTheRegistration() {
        val pins = Pins(); pin(pins, high, ByteArray(65) { 1 })
        val registry = registry(low, pins, Revocations())
        val id = begin(registry, false)
        assertNull(registry.registerForTest(id, Channel(high, keyHigh)))
        assertEquals(TlsAttemptState.Rejected(TlsEnd.PIN_CHANGED), registry.state(id))
    }

    @Test fun theChannelOfAnotherDeviceThanExpectedIsRejected() {
        val pins = Pins(); pin(pins, high, keyHigh)
        val registry = registry(low, pins, Revocations())
        val id = begin(registry, true, "00000000-0000-4000-8000-000000000003")
        val channel = Channel(high, keyHigh)
        assertNull(registry.registerForTest(id, channel))
        assertEquals(1, channel.closes.get())
    }

    // S2 forget after registration, use gate

    private class Registered(val registry: TlsConnectionRegistry, val session: TlsSession, val channel: Channel, val pins: Pins, val sink: Sink, val id: TlsAttemptId)

    private fun registered(): Registered {
        val pins = Pins(); val sink = Sink(); pin(pins, high, keyHigh)
        val registry = registry(low, pins, Revocations(), sink)
        val id = begin(registry, true, high)
        val channel = Channel(high, keyHigh)
        return Registered(registry, registry.registerForTest(id, channel)!!, channel, pins, sink, id)
    }

    @Test fun abortClosesTheSessionAndNothingIsUsableAfterIt() {
        val r = registered()
        r.registry.abort(high)
        assertFalse(r.session.isUsable)
        assertFalse(r.session.send(byteArrayOf(1)))
        assertEquals(0, r.channel.sentCount)
        assertEquals(1, r.channel.closes.get())
        assertEquals(TlsAttemptState.Closed(TlsEnd.ABORTED), r.registry.state(r.id))
        assertEquals(listOf(TlsEnd.ABORTED), r.sink.ended.map { it.second })
    }

    /** The gate alone is enough: even if no one calls abort, a session whose pin is gone is not usable and is closed by the failed use. */
    @Test fun theGateStopsASessionWhoseTrustIsGoneWithoutAnyAbort() {
        val r = registered()
        r.pins.peers.remove(high)                                // Forget removed the pin; its hook has not run (yet)
        assertFalse(r.session.send(byteArrayOf(1)))
        assertEquals(0, r.channel.sentCount)
        assertEquals(1, r.channel.closes.get())
        assertEquals(listOf(TlsEnd.NO_PIN), r.sink.ended.map { it.second })
    }

    @Test fun incomingBytesAreDroppedAfterTheTrustIsGone() {
        val r = registered()
        val received = mutableListOf<Byte>()
        r.session.setReceiver { bytes, _ -> received += bytes.toList() }
        r.channel.receive(byteArrayOf(1))
        r.pins.peers.remove(high)
        r.channel.receive(byteArrayOf(2))
        assertEquals("bytes that arrive after the Forget are not delivered", listOf<Byte>(1), received)
    }

    /** A send that already passed the gate completes; the Forget that starts during it takes effect for the NEXT operation. */
    @Test fun anOperationAlreadyRunningCompletesAndNoNewOneStarts() {
        val r = registered()
        r.channel.onSend = { r.pins.peers.remove(high) }         // the Forget happens while the first send is in progress
        assertTrue(r.session.send(byteArrayOf(1)))
        assertFalse(r.session.send(byteArrayOf(2)))
        assertEquals(1, r.channel.sentCount)
    }

    @Test fun abortOfAnotherPeerLeavesTheSessionAlone() {
        val r = registered()
        r.registry.abort("00000000-0000-4000-8000-000000000003")
        assertTrue(r.session.isUsable)
        assertEquals(0, r.channel.closes.get())
    }

    @Test fun abortTellsARunningHandshakeWhosePeerIsNotKnownYet() {
        val registry = registry(low, Pins(), Revocations())
        val id = begin(registry, false)
        registry.abort(high)
        assertEquals("the handshake is notified (HandshakeHandle.revocationChanged), not ended", listOf<String?>(high), cancels.toList())
        assertEquals(TlsAttemptState.Authenticating, registry.state(id))
    }

    @Test fun abortEndsARunningHandshakeOfThatPeer() {
        val registry = registry(low, Pins(), Revocations())
        val id = begin(registry, true, high)
        registry.abort(high)
        assertEquals(TlsAttemptState.Rejected(TlsEnd.ABORTED), registry.state(id))
        assertTrue("the stream of the handshake is closed", cancels.contains(null))
    }

    // S3 late callbacks, idempotence

    @Test fun aLateCompletionAfterAbortPublishesNothingAndClosesTheChannel() {
        val pins = Pins(); val sink = Sink(); pin(pins, high, keyHigh)
        val registry = registry(low, pins, Revocations(), sink)
        val id = begin(registry, true, high)
        registry.abort(high)
        val channel = Channel(high, keyHigh)
        assertNull(registry.registerForTest(id, channel))
        assertEquals(1, channel.closes.get())
        assertTrue(sink.registered.isEmpty())
        assertEquals(TlsAttemptState.Rejected(TlsEnd.ABORTED), registry.state(id))
    }

    @Test fun aCallbackOfAnOlderAttemptNeverTouchesTheNewerOne() {
        val pins = Pins(); pin(pins, high, keyHigh)
        val registry = registry(low, pins, Revocations())
        val old = begin(registry, true, high)
        registry.attemptFailed(old, TlsEnd.TRANSPORT_FAILED)
        val newer = begin(registry, true, high)
        val newChannel = Channel(high, keyHigh)
        val session = registry.registerForTest(newer, newChannel)!!
        val late = Channel(high, keyHigh)
        assertNull(registry.registerForTest(old, late))
        registry.attemptFailed(old, TlsEnd.AUTHENTICATION_FAILED)
        registry.close(old)
        assertEquals(1, late.closes.get())
        assertTrue(session.isUsable)
        assertEquals(0, newChannel.closes.get())
        assertEquals(TlsAttemptState.Authenticated, registry.state(newer))
    }

    @Test fun aDuplicateCompletionDoesNotReplaceOrCloseTheRegisteredSession() {
        val r = registered()
        val second = Channel(high, keyHigh)
        assertNull(r.registry.registerForTest(r.id, second))
        assertEquals(1, second.closes.get())
        assertEquals(0, r.channel.closes.get())
        assertTrue(r.session.isUsable)
        assertEquals(1, r.sink.registered.size)
    }

    @Test fun closeBeforeSuccessWinsAndCloseAfterSuccessEndsTheSessionOnce() {
        val pins = Pins(); val sink = Sink(); pin(pins, high, keyHigh)
        val registry = registry(low, pins, Revocations(), sink)
        val first = begin(registry, true, high)
        registry.close(first)
        val late = Channel(high, keyHigh)
        assertNull(registry.registerForTest(first, late))
        assertEquals(1, late.closes.get())

        val second = begin(registry, true, high)
        val channel = Channel(high, keyHigh)
        val session = registry.registerForTest(second, channel)!!
        session.close(); session.close(); registry.close(second); registry.abort(high)
        channel.peerClosed()
        assertEquals("ended exactly once", listOf(TlsEnd.LOCAL_CLOSE), sink.ended.map { it.second })
        assertEquals("closed exactly once", 1, channel.closes.get())
    }

    @Test fun aTerminalAttemptNeverBecomesActiveAgain() {
        val registry = registry(low, Pins(), Revocations())
        val id = begin(registry, true, high)
        registry.attemptFailed(id, TlsEnd.TRANSPORT_FAILED)
        assertFalse(registry.markAuthenticating(id))
        assertEquals(TlsAttemptState.Rejected(TlsEnd.TRANSPORT_FAILED), registry.state(id))
    }

    @Test fun thePeerClosingEndsTheSessionOnce() {
        val r = registered()
        r.channel.peerClosed(); r.channel.peerClosed()
        assertFalse(r.session.isUsable)
        assertEquals(TlsAttemptState.Closed(TlsEnd.PEER_CLOSED), r.registry.state(r.id))
        assertEquals(1, r.sink.ended.size)
    }

    // S4 arbitration

    /** One table, shared with the macOS test (TlsConnectionRegistryTests.arbitrationTable): the same inputs, the same answers. */
    private data class Row(val local: String, val remote: String, val existing: ConnectionArbitration.Side, val candidate: ConnectionArbitration.Side, val replaces: Boolean)
    private fun side(initiatedLocally: Boolean, established: Boolean) = ConnectionArbitration.Side(initiatedLocally, established)

    @Test fun theSharedRuleAnswersTheTable() {
        val table = listOf(
            Row("a", "b", side(false, false), side(true, false), true),     // V1: preferred (local a) dials, replaces a handshaking incoming
            Row("a", "b", side(true, false), side(false, false), false),
            Row("b", "a", side(true, false), side(false, false), true),     // the same pair seen from b
            Row("b", "a", side(false, false), side(true, false), false),
            Row("a", "b", side(false, true), side(true, false), false),     // V1: an established one always wins
            Row("a", "b", side(false, true), side(true, true), true),       // TLS: both established, preferred wins
            Row("a", "b", side(true, true), side(false, true), false),
            Row("b", "a", side(true, true), side(false, true), true),
            Row("b", "a", side(false, true), side(true, true), false),
            Row("a", "b", side(true, true), side(true, true), false),       // same initiator twice: keep the existing one
            Row("a", "b", side(false, true), side(false, true), false),
        )
        table.forEachIndexed { index, row ->
            assertEquals("row $index", row.replaces, ConnectionArbitration.candidateReplaces(row.local, row.remote, row.existing, row.candidate))
        }
    }

    /** Both devices dial each other. X is initiated by `low` (the preferred initiator), Y by `high`. Each device sees X and Y complete in either order; both keep X. */
    @Test fun bothDevicesConvergeOnTheSameConnectionInEveryOrder() {
        for ((lowFirst, highFirst) in listOf(true to true, true to false, false to true, false to false)) {
            assertEquals("low (orders $lowFirst, $highFirst)", "X", completeBoth(low, high, keyHigh, xInitiatedLocally = true, xFirst = lowFirst))
            assertEquals("high (orders $lowFirst, $highFirst)", "X", completeBoth(high, low, keyLow, xInitiatedLocally = false, xFirst = highFirst))
        }
    }

    private fun completeBoth(local: String, remote: String, remoteKey: ByteArray, xInitiatedLocally: Boolean, xFirst: Boolean): String {
        val pins = Pins(); pin(pins, remote, remoteKey)
        val registry = registry(local, pins, Revocations())
        val x = begin(registry, xInitiatedLocally); val y = begin(registry, !xInitiatedLocally)
        val cx = Channel(remote, remoteKey); val cy = Channel(remote, remoteKey)
        val order = if (xFirst) listOf(x to cx, y to cy) else listOf(y to cy, x to cx)
        order.forEach { (id, channel) -> registry.registerForTest(id, channel) }
        val usable = listOf(Triple("X", x, cx), Triple("Y", y, cy)).filter { registry.state(it.second) == TlsAttemptState.Authenticated }
        assertEquals("exactly one connection stays", 1, usable.size)
        listOf(x to cx, y to cy).filter { registry.state(it.first) != TlsAttemptState.Authenticated }.forEach { assertEquals("the loser is closed exactly once", 1, it.second.closes.get()) }
        return usable.first().first
    }

    @Test fun aRepeatedAttemptAfterTheLoserClosedRegistersNormally() {
        val pins = Pins(); pin(pins, high, keyHigh)
        val registry = registry(low, pins, Revocations())
        val first = begin(registry, true, high)
        assertNotNull(registry.registerForTest(first, Channel(high, keyHigh)))
        registry.close(first)
        val again = begin(registry, true, high)
        assertNotNull(registry.registerForTest(again, Channel(high, keyHigh)))
        assertEquals(TlsAttemptState.Authenticated, registry.state(again))
    }

    @Test fun twoIncomingConnectionsOfTheSamePeerKeepTheFirst() {
        val pins = Pins(); pin(pins, high, keyHigh)
        val registry = registry(low, pins, Revocations())
        val a = begin(registry, false); val b = begin(registry, false)
        val ca = Channel(high, keyHigh); val cb = Channel(high, keyHigh)
        assertNotNull(registry.registerForTest(a, ca))
        assertNull(registry.registerForTest(b, cb))
        assertEquals(TlsAttemptState.Rejected(TlsEnd.DUPLICATE), registry.state(b))
        assertEquals(1, cb.closes.get())
        assertEquals(0, ca.closes.get())
    }

    // S5 identity reset

    @Test fun aRegistrationWithAReplacedIdentityIsRejected() {
        val pins = Pins(); pin(pins, high, keyHigh)
        val registry = registry(low, pins, Revocations())
        val id = begin(registry, false)                          // started with ownKey
        val changed = ByteArray(65) { 6 }; identity = changed; lifecycle.rotateUnproven({}, { IdentityRead.Present(changed) })   // Reset identity happened during the handshake
        val channel = Channel(high, keyHigh)
        assertNull(registry.registerForTest(id, channel))
        assertEquals(TlsAttemptState.Rejected(TlsEnd.IDENTITY_CHANGED), registry.state(id))
        assertEquals(1, channel.closes.get())
    }

    @Test fun resetIdentityEndsHandshakesAndSessionsAndLateCompletionsPublishNothing() {
        val pins = Pins(); val sink = Sink(); pin(pins, high, keyHigh)
        val registry = registry(low, pins, Revocations(), sink)
        val running = begin(registry, true, high)
        val established = begin(registry, false)
        val session = registry.registerForTest(established, Channel(high, keyHigh))!!
        registry.abortAll()
        assertFalse(session.isUsable)
        assertEquals(TlsAttemptState.Rejected(TlsEnd.ABORTED), registry.state(running))
        val late = Channel(high, keyHigh)
        assertNull(registry.registerForTest(running, late))
        assertEquals(1, late.closes.get())
        assertEquals(1, sink.registered.size)
    }

    // The real locks: real AndroidTrustRegistry, RevocationLedger, TrustTransactions, DeviceForget, ForgetFlow and real threads.

    private val ecKey = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
    private val x963 = AndroidKeystoreIdentityKey.x963(ecKey.public as ECPublicKey)
    private val validKey = Base64.getEncoder().encodeToString(x963)
    private val peer = "abcdefab-1111-4aaa-8bbb-cccccccccccc"

    private inner class Real {
        val trustPrefs = InMemoryPreferences()
        val ledger = RevocationLedger(InMemoryPreferences())
        val trust = AndroidTrustRegistry(trustPrefs, ledger)
        val deviceRegistry = DeviceRegistry(trust)
        val transactions = TrustTransactions(deviceRegistry)
        val deviceForget = DeviceForget(ledger, deviceRegistry, BridgeySettings(InMemoryPreferences(), "Phone")) { }
        val sink = Sink()
        val registry: TlsConnectionRegistry
        val forgetFlow: ForgetFlow

        init {
            trust.save(peer, "Mac", validKey)
            identity = ownKey
            registry = TlsConnectionRegistry.create(
                TlsConnectionRegistry.Environment(low, TlsPinDirectory(trust, ledger), TlsRevocationView(ledger), TlsIdentityLifecycle({ IdentityRead.Present(ownKey) }, { it() }, null), trust::trustGeneration),
                transactions,
            ).also { it.sink = sink }
            forgetFlow = ForgetFlow(
                forget = { id -> transactions.underLock { deviceForget.forget(id) } },
                effects = ForgetFlow.Effects(cancelQrRepair = {}, resetDeviceState = {}, endSession = { registry.abort(it) }, report = { _, _ -> }),
            )
        }
    }

    private fun awaitBlocked(thread: Thread) {
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
        while (thread.state != Thread.State.BLOCKED) { check(System.nanoTime() < deadline) { "thread never blocked on the trust lock" }; Thread.yield() }
    }

    /** A Forget that holds the trust lock while the registration arrives: the registration blocks on the monitor and, when the Forget is done, finds the pin gone. */
    @Test fun aRegistrationBlockedBehindARunningForgetIsRejected() {
        val real = Real()
        val id = real.registry.beginAttempt(false, null, ownKey) { }.also { real.registry.markAuthenticating(it) }
        val channel = Channel(peer, x963)
        val insideForget = CountDownLatch(1); val release = CountDownLatch(1)
        val forget = Thread { real.transactions.underLock { insideForget.countDown(); release.await(); real.deviceForget.forget(peer) } }
        forget.start(); assertTrue(insideForget.await(10, TimeUnit.SECONDS))
        var result: TlsSession? = null
        val registration = Thread { result = real.registry.registerForTest(id, channel) }
        registration.start(); awaitBlocked(registration)
        release.countDown(); forget.join(); registration.join()
        assertNull("no session for a forgotten peer", result)
        assertTrue(real.registry.state(id) is TlsAttemptState.Rejected)
        assertEquals(1, channel.closes.get())
        assertTrue(real.sink.registered.isEmpty())
    }

    @Test fun aRegistrationThatWinsBeforeForgetIsClosedWhenForgetReturns() {
        val real = Real()
        val id = real.registry.beginAttempt(false, null, ownKey) { }.also { real.registry.markAuthenticating(it) }
        val channel = Channel(peer, x963)
        val session = real.registry.registerForTest(id, channel)!!
        assertTrue(session.isUsable)
        real.forgetFlow.run(peer)
        assertFalse("after Forget returns the session is not usable", session.isUsable)
        assertFalse(session.send(byteArrayOf(1)))
        assertEquals(1, channel.closes.get())
        assertEquals(listOf(TlsEnd.ABORTED), real.sink.ended.map { it.second })
    }

    /** Registration and Forget started together, many times. Whatever the interleaving: when both have returned the attempt is NOT authenticated and nothing is usable. */
    @Test fun registrationRacingForgetNeverLeavesAUsableSession() {
        repeat(300) { iteration ->
            val real = Real()
            val id = real.registry.beginAttempt(false, null, ownKey) { }.also { real.registry.markAuthenticating(it) }
            val channel = Channel(peer, x963)
            val barrier = CyclicBarrier(2)
            var session: TlsSession? = null
            val registration = Thread { barrier.await(); session = real.registry.registerForTest(id, channel) }
            val forget = Thread { barrier.await(); real.forgetFlow.run(peer) }
            registration.start(); forget.start(); registration.join(10_000); forget.join(10_000)
            assertFalse("iteration $iteration: a thread did not finish (deadlock?)", registration.isAlive || forget.isAlive)
            val state = real.registry.state(id)
            assertTrue("iteration $iteration: $state", state is TlsAttemptState.Closed || state is TlsAttemptState.Rejected)
            assertFalse("iteration $iteration", session?.isUsable ?: false)
            assertEquals("iteration $iteration: the channel is closed exactly once", 1, channel.closes.get())
        }
    }

    @Test fun abortRacingRegistrationAndUseDoesNotDeadlockOrLeaveAnOpenSession() {
        repeat(200) { iteration ->
            val real = Real()
            val id = real.registry.beginAttempt(false, null, ownKey) { }.also { real.registry.markAuthenticating(it) }
            val channel = Channel(peer, x963)
            val barrier = CyclicBarrier(3)
            var session: TlsSession? = null
            val registration = Thread { barrier.await(); session = real.registry.registerForTest(id, channel) }
            val abort = Thread { barrier.await(); real.registry.abort(peer) }
            val use = Thread { barrier.await(); repeat(20) { session?.send(byteArrayOf(1)) } }
            listOf(registration, abort, use).forEach { it.start() }
            listOf(registration, abort, use).forEach { it.join(10_000) }
            assertFalse("iteration $iteration: deadlock?", registration.isAlive || abort.isAlive || use.isAlive)
            real.registry.abort(peer)                            // the hook may run before or after the registration; after it, nothing remains
            assertFalse("iteration $iteration", session?.isUsable ?: false)
            assertEquals("iteration $iteration", 1, channel.closes.get())
        }
    }
}
