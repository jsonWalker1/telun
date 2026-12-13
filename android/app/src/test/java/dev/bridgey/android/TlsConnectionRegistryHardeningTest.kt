package dev.bridgey.android

import java.io.File
import java.lang.reflect.Modifier
import java.security.KeyPairGenerator
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.util.Base64
import java.util.concurrent.CountDownLatch
import java.util.concurrent.CyclicBarrier
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * C2.2 (M1-M4) over the REAL trust registry, ledger, TrustTransactions, DeviceForget and real threads, plus deterministic single-thread interleavings. The channel fake has the
 * semantics of the real SecureChannel (a close before the handler is installed is replayed exactly once); the real channel is tested in :core:tls-auth (AuthenticatorTest).
 */
class TlsConnectionRegistryHardeningTest {
    private val low = "00000000-0000-4000-8000-000000000001"      // the lower deviceId: the preferred initiator
    private val peer = "abcdefab-1111-4aaa-8bbb-cccccccccccc"
    private val ownKey = ByteArray(65) { 5 }

    private fun newKey(): ByteArray = AndroidKeystoreIdentityKey.x963(
        KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair().public as ECPublicKey,
    )
    private val keyA = newKey()
    private val keyB = newKey()
    private fun b64(bytes: ByteArray) = Base64.getEncoder().encodeToString(bytes)

    private class Channel(override val peerDeviceId: String, override val peerIdentityKey: ByteArray) : TlsAuthenticatedChannel {
        override val connectionId: ByteArray = ByteArray(0)
        val closes = AtomicInteger()
        val sent = AtomicInteger()
        @Volatile var onInstall: (() -> Unit)? = null
        private val lock = Any()
        private var closedHandler: (() -> Unit)? = null
        private var peerHasClosed = false
        private var closeDelivered = false
        override fun send(payload: ByteArray) { sent.incrementAndGet() }
        override fun setReceiver(handler: (ByteArray) -> Unit) {}
        override fun onClosed(handler: () -> Unit) { synchronized(lock) { closedHandler = handler }; onInstall?.invoke(); deliver() }
        override fun close() { closes.incrementAndGet() }
        fun peerClosed() { synchronized(lock) { peerHasClosed = true }; deliver() }
        private fun deliver() {
            val h = synchronized(lock) { val x = closedHandler; if (!peerHasClosed || closeDelivered || x == null) return; closeDelivered = true; x }
            h()
        }
    }

    /** Records what the sink was told, per session, in order. */
    private class Sink : TlsSessionSink {
        private val lock = Any()
        val log = mutableListOf<Pair<Long, String>>()
        @Volatile var onRegistered: ((TlsSession) -> Unit)? = null
        override fun sessionRegistered(session: TlsSession) { synchronized(lock) { log += session.id.value to "R" }; onRegistered?.invoke(session) }
        override fun sessionEnded(session: TlsSession, reason: TlsEnd) { synchronized(lock) { log += session.id.value to "E:$reason" } }
        fun of(id: TlsAttemptId): List<String> = synchronized(lock) { log.filter { it.first == id.value }.map { it.second } }
        fun all(): List<Pair<Long, String>> = synchronized(lock) { log.toList() }
    }

    @Volatile private var identity: ByteArray? = ownKey
    private var lifecycle: TlsIdentityLifecycle = lifecycleOf { identity }
    private fun lifecycleOf(read: () -> ByteArray?) = TlsIdentityLifecycle({ read()?.let { IdentityRead.Present(it) } ?: IdentityRead.Absent }, { it() }, null)

    private inner class Real(local: String = low) {
        val trust = AndroidTrustRegistry(InMemoryPreferences(), RevocationLedger(InMemoryPreferences()).also { ledger = it })
        lateinit var ledger: RevocationLedger
        val deviceRegistry = DeviceRegistry(trust)
        val transactions = TrustTransactions(deviceRegistry)
        val deviceForget = DeviceForget(ledger, deviceRegistry, BridgeySettings(InMemoryPreferences(), "Phone")) { }
        val sink = Sink()
        val registry: TlsConnectionRegistry
        val forgetFlow: ForgetFlow

        init {
            trust.save(peer, "Mac", b64(keyA))
            identity = ownKey
            lifecycle = lifecycleOf { identity }
            registry = TlsConnectionRegistry.create(
                TlsConnectionRegistry.Environment(local, TlsPinDirectory(trust, ledger), TlsRevocationView(ledger), lifecycle, trust::trustGeneration), transactions,
            ).also { it.sink = sink }
            forgetFlow = ForgetFlow(
                forget = { id -> transactions.underLock { deviceForget.forget(id) } },
                effects = ForgetFlow.Effects(cancelQrRepair = {}, resetDeviceState = {}, endSession = { registry.abort(it) }, report = { _, _ -> }),
            )
        }

        fun attempt(locally: Boolean = false): TlsAttemptId = registry.beginAttempt(locally, null, ownKey) { }.also { registry.markAuthenticating(it) }
        fun session(key: ByteArray = keyA, locally: Boolean = false): Triple<TlsSession, Channel, TlsAttemptId> {
            val id = attempt(locally); val channel = Channel(peer, key)
            return Triple(registry.registerForTest(id, channel)!!, channel, id)
        }
    }

    // ---------- M1: the transaction is required

    @Test fun noConstructorTakesADefaultOrIsPublic() {
        val constructors = TlsConnectionRegistry::class.java.declaredConstructors
        assertTrue(constructors.isNotEmpty())
        // A Kotlin default argument would add a synthetic constructor with an Int mask; the accessor the companion uses has none.
        assertTrue("no default argument", constructors.none { c -> c.parameterTypes.any { it == Int::class.javaPrimitiveType } })
        assertTrue("every real constructor is private (the compiler's synthetic accessor for the companion factories is the only other one)", constructors.filter { !it.isSynthetic }.all { Modifier.isPrivate(it.modifiers) })
    }

    @Test fun noProductionSourceUsesTheTestFactory() {
        val root = File(System.getProperty("user.dir"), "src/main/java")
        assertTrue("source root found: $root", root.isDirectory)
        val offenders = root.walkTopDown().filter { it.isFile && it.extension == "kt" }.filter { f ->
            val text = f.readText()
            (f.name != "TlsConnectionRegistry.kt" && (text.contains("TlsConnectionRegistry.createForTest") || text.contains("registerForTest"))) ||
                (f.name != "TlsAdapters.kt" && text.contains("TlsIdentitySigner.createForTest"))
        }.map { it.name }.toList()
        assertTrue("createForTest is for tests only: $offenders", offenders.isEmpty())
    }

    @Test fun theProductionFactoryRegistersOnlyUnderTheTrustLock() {
        val real = Real()
        val id = real.attempt()
        val channel = Channel(peer, keyA)
        val holding = CountDownLatch(1); val release = CountDownLatch(1)
        val holder = Thread { real.transactions.underLock { holding.countDown(); release.await() } }
        holder.start(); assertTrue(holding.await(10, TimeUnit.SECONDS))
        var result: TlsSession? = null
        val registration = Thread { result = real.registry.registerForTest(id, channel) }
        registration.start()
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
        while (registration.state != Thread.State.BLOCKED) { check(System.nanoTime() < deadline) { "registration never waited for the trust lock" }; Thread.yield() }
        assertNull("nothing is registered while the trust lock is held elsewhere", result)
        assertEquals(TlsAttemptState.Authenticating, real.registry.state(id))
        release.countDown(); holder.join(); registration.join()
        assertNotNull(result)
    }

    @Test fun aFailingTransactionPublishesNothingAndClosesTheChannel() {
        val sink = Sink()
        val registry = TlsConnectionRegistry.createForTest(
            TlsConnectionRegistry.Environment(low, PinsOf(keyA), NoRevocations, lifecycleOf { ownKey }, { 1L }),
        ) { throw IllegalStateException("the trust lock could not be taken") }.also { it.sink = sink }
        val id = registry.beginAttempt(false, null, ownKey) { }.also { registry.markAuthenticating(it) }
        val channel = Channel(peer, keyA)
        try { registry.registerForTest(id, channel); fail("the failure must surface") } catch (expected: IllegalStateException) { }
        assertEquals(TlsAttemptState.Rejected(TlsEnd.TRANSACTION_FAILED), registry.state(id))
        assertEquals(1, channel.closes.get())
        assertTrue(sink.all().isEmpty())
    }

    private class PinsOf(private val key: ByteArray) : dev.bridgey.core.tlsauth.PinDirectory {
        override fun pinnedPeer(deviceId: String) = dev.bridgey.core.tlsauth.PinnedPeer(deviceId, key)
    }
    private object NoRevocations : dev.bridgey.core.tlsauth.RevocationView { override fun isRevocationPending(deviceId: String) = false }

    // ---------- M2: the trust generation, through the real production paths of trust change

    @Test fun aPinReplacedByAnotherKeyRejectsTheOldSession() {
        val real = Real(); val (session, channel, id) = real.session()
        real.trust.save(peer, "Mac", b64(keyB))
        assertFalse(session.send(byteArrayOf(1)))
        assertEquals(0, channel.sent.get()); assertEquals(1, channel.closes.get())
        assertEquals(TlsAttemptState.Closed(TlsEnd.TRUST_CHANGED), real.registry.state(id))
    }

    @Test fun aToBToAKeepsTheOldSessionRejected() {
        val real = Real(); val (session, _, _) = real.session()
        real.trust.save(peer, "Mac", b64(keyB))
        real.trust.save(peer, "Mac", b64(keyA))                 // the pin is the same as when the session was registered, and nobody used the session in between
        assertFalse("the generation moved twice, the equal pin proves nothing", session.isUsable)
    }

    @Test fun forgetAndThePairingOfTheSameKeyDoNotReviveTheOldSessionEvenWithoutAnyHook() {
        val real = Real(); val (session, channel, _) = real.session()
        assertTrue(real.transactions.underLock { real.deviceForget.forget(peer) } is DeviceForget.Result.Completed)   // no abort: the hook did not run
        assertTrue(real.trust.replacePin(peer, null, b64(keyA), "Mac", 1L) is PinWriteResult.Created)                // the QR path, the same key
        assertFalse(session.isUsable)
        assertFalse(session.send(byteArrayOf(1)))
        assertEquals(0, channel.sent.get())
    }

    @Test fun rePairingThroughSaveWithTheSameKeyAfterForgetDoesNotReviveEither() {
        val real = Real(); val (session, _, _) = real.session()
        real.transactions.underLock { real.deviceForget.forget(peer) }
        assertTrue(real.deviceRegistry.remember(peer, "Mac", b64(keyA)))
        assertFalse(session.isUsable)
    }

    @Test fun aRefreshWithTheSameKeyAndMetadataKeepTheSessionValid() {
        val real = Real(); val (session, _, _) = real.session()
        real.trust.save(peer, "Mac renamed", b64(keyA))
        real.trust.updateMetadata(peer, "Mac", "macos", "computer", 1, 5L)
        assertTrue(real.trust.replacePin(peer, b64(keyA), b64(keyA), "Mac", 9L) is PinWriteResult.Refreshed)
        assertTrue("a connection's bookkeeping must not end its session", session.isUsable)
    }

    @Test fun anIdentityChangeEndsTheSessionAtTheGate() {
        val real = Real(); val (session, _, id) = real.session()
        val changed = ByteArray(65) { 6 }; identity = changed; lifecycle.rotateUnproven({}, { IdentityRead.Present(changed) })
        assertFalse(session.isUsable)
        assertEquals(TlsAttemptState.Closed(TlsEnd.IDENTITY_CHANGED), real.registry.state(id))
    }

    @Test fun repeatedInvalidationIsIdempotent() {
        val real = Real(); val (session, channel, id) = real.session()
        real.trust.save(peer, "Mac", b64(keyB))
        repeat(3) { session.isUsable; real.registry.abort(peer); real.registry.abortAll(); real.registry.close(id) }
        assertEquals(1, channel.closes.get())
        assertEquals(listOf("R", "E:TRUST_CHANGED"), real.sink.of(id))
    }

    @Test fun aPinChangeRacingUseNeverLeavesAUsableSession() {
        repeat(300) { i ->
            val real = Real(); val (session, channel, _) = real.session()
            val barrier = CyclicBarrier(2)
            val use = Thread { barrier.await(); repeat(30) { session.send(byteArrayOf(1)) } }
            val change = Thread { barrier.await(); real.trust.save(peer, "Mac", b64(keyB)) }
            use.start(); change.start(); use.join(10_000); change.join(10_000)
            assertFalse("iteration $i: deadlock?", use.isAlive || change.isAlive)
            assertFalse("iteration $i", session.isUsable)
            assertEquals("iteration $i", 1, channel.closes.get())
        }
    }

    @Test fun aPinChangeRacingRegistrationNeverLeavesAUsableSession() {
        repeat(300) { i ->
            val real = Real(); val id = real.attempt(); val channel = Channel(peer, keyA)
            val barrier = CyclicBarrier(2)
            var session: TlsSession? = null
            val registration = Thread { barrier.await(); session = real.registry.registerForTest(id, channel) }
            val change = Thread { barrier.await(); real.transactions.underLock { real.trust.save(peer, "Mac", b64(keyB)) } }
            registration.start(); change.start(); registration.join(10_000); change.join(10_000)
            assertFalse("iteration $i: deadlock?", registration.isAlive || change.isAlive)
            assertFalse("iteration $i: the pin is B, the channel proved A", session?.isUsable ?: false)
            assertEquals("iteration $i", 1, channel.closes.get())
        }
    }

    // ---------- M3: a close is never lost

    @Test fun aCloseBeforeTheHandlerIsInstalledEndsTheSessionAndFreesTheSlot() {
        val real = Real(); val id = real.attempt(); val channel = Channel(peer, keyA)
        channel.peerClosed()                                     // the socket died between `Authenticated` and the registration
        val session = real.registry.registerForTest(id, channel)!!
        assertFalse(session.isUsable)
        assertEquals(TlsAttemptState.Closed(TlsEnd.PEER_CLOSED), real.registry.state(id))
        assertTrue("a session that was dead before it was published is never shown as active", real.sink.all().isEmpty())
        assertNotNull("the slot is free: the next connection of the peer registers", real.session(locally = true).first)
    }

    @Test fun aCloseDuringTheInstallationIsDeliveredOnce() {
        val real = Real(); val id = real.attempt(); val channel = Channel(peer, keyA)
        channel.onInstall = { channel.peerClosed() }             // closes while the handler is being installed
        val session = real.registry.registerForTest(id, channel)!!
        assertFalse(session.isUsable)
        assertEquals(TlsAttemptState.Closed(TlsEnd.PEER_CLOSED), real.registry.state(id))
        assertEquals(1, channel.closes.get())
    }

    @Test fun aCloseRightAfterTheInstallationAndRepeatedClosesEndItOnce() {
        val real = Real(); val (session, channel, id) = real.session()
        channel.peerClosed(); channel.peerClosed(); session.close(); real.registry.close(id)
        assertEquals(listOf("R", "E:PEER_CLOSED"), real.sink.of(id))
        assertEquals(1, channel.closes.get())
    }

    @Test fun aCloseRacingRegistrationNeverLeavesAZombie() {
        repeat(300) { i ->
            val real = Real(); val id = real.attempt(); val channel = Channel(peer, keyA)
            val barrier = CyclicBarrier(2)
            val registration = Thread { barrier.await(); real.registry.registerForTest(id, channel) }
            val close = Thread { barrier.await(); channel.peerClosed() }
            registration.start(); close.start(); registration.join(10_000); close.join(10_000)
            assertFalse("iteration $i: deadlock?", registration.isAlive || close.isAlive)
            val state = real.registry.state(id)
            assertTrue("iteration $i: $state", state is TlsAttemptState.Closed || state is TlsAttemptState.Rejected)
            assertNotNull("iteration $i: the slot is free", real.session(locally = true).first)
        }
    }

    // ---------- M4: ordered events, nothing dead or beaten is shown as active

    @Test fun anAbortBetweenTheCommitAndThePublicationShowsTheSinkNothing() {
        val sink = Sink(); lateinit var registry: TlsConnectionRegistry
        registry = TlsConnectionRegistry.createForTest(TlsConnectionRegistry.Environment(low, PinsOf(keyA), NoRevocations, lifecycleOf { ownKey }, { 1L })) { body -> body(); registry.abort(peer) }.also { it.sink = sink }
        val id = registry.beginAttempt(false, null, ownKey) { }.also { registry.markAuthenticating(it) }
        val channel = Channel(peer, keyA)
        val session = registry.registerForTest(id, channel)!!
        assertFalse(session.isUsable)
        assertEquals(TlsAttemptState.Closed(TlsEnd.ABORTED), registry.state(id))
        assertTrue("neither event reaches the sink", sink.all().isEmpty())
        assertEquals(1, channel.closes.get())
    }

    @Test fun aFinishBetweenTheCommitAndThePublicationShowsTheSinkNothing() {
        val sink = Sink(); lateinit var registry: TlsConnectionRegistry; var attempt: TlsAttemptId? = null
        registry = TlsConnectionRegistry.createForTest(TlsConnectionRegistry.Environment(low, PinsOf(keyA), NoRevocations, lifecycleOf { ownKey }, { 1L })) { body -> body(); registry.close(attempt!!) }.also { it.sink = sink }
        val id = registry.beginAttempt(false, null, ownKey) { }.also { registry.markAuthenticating(it); attempt = it }
        registry.registerForTest(id, Channel(peer, keyA))
        assertTrue(sink.all().isEmpty())
    }

    @Test fun theLoserEndsInTheStepTheWinnerCommitsAndIsNeverShownAfterIt() {
        val real = Real()
        val (loser, _, loserId) = real.session(locally = false)     // the non-preferred initiator registered first
        var loserUsableWhenWinnerWasShown: Boolean? = null
        real.sink.onRegistered = { s -> if (s.id != loserId) loserUsableWhenWinnerWasShown = loser.isUsable }
        val (winner, _, winnerId) = real.session(locally = true)    // `low` is local, so the locally initiated one wins
        assertTrue(winner.isUsable); assertFalse(loser.isUsable)
        assertEquals(false, loserUsableWhenWinnerWasShown)
        assertEquals(listOf("R", "E:SUPERSEDED"), real.sink.of(loserId))
        assertEquals(listOf("R"), real.sink.of(winnerId))
        val order = real.sink.all().map { it.second }
        assertEquals("the loser is ended before the winner is registered", listOf("R", "E:SUPERSEDED", "R"), order)
    }

    @Test fun aSinkThatReEntersTheRegistryStillSeesRegisteredBeforeEnded() {
        val real = Real()
        real.sink.onRegistered = { real.registry.abort(peer) }
        val (_, _, id) = real.session()
        assertEquals(listOf("R", "E:ABORTED"), real.sink.of(id))
    }

    @Test fun theSinkOrderHoldsUnderConcurrentRegistrationArbitrationAndAbort() {
        repeat(300) { i ->
            val real = Real()
            val ids = listOf(real.attempt(false), real.attempt(true), real.attempt(false))
            val channels = ids.map { Channel(peer, keyA) }
            val barrier = CyclicBarrier(ids.size + 1)
            val threads = ids.indices.map { n -> Thread { barrier.await(); real.registry.registerForTest(ids[n], channels[n]) } } + Thread { barrier.await(); real.registry.abort(peer) }
            threads.forEach { it.start() }; threads.forEach { it.join(10_000) }
            assertFalse("iteration $i: deadlock?", threads.any { it.isAlive })
            real.registry.abort(peer)
            for (id in ids) {
                val events = real.sink.of(id)
                assertTrue("iteration $i: $events", events == emptyList<String>() || events[0] == "R" && (events.size == 1 || events.size == 2 && events[1].startsWith("E:")))
            }
            assertEquals("iteration $i: no session is left usable", 0, ids.count { real.registry.state(it) == TlsAttemptState.Authenticated })
            ids.indices.forEach { assertEquals("iteration $i: every channel is closed exactly once", 1, channels[it].closes.get()) }
        }
    }

    // ---------- integration regressions

    @Test fun manyAttemptsOfTheSamePeerLeaveExactlyOneSession() {
        repeat(200) { i ->
            val real = Real()
            val attempts = (0 until 6).map { real.attempt(locally = it % 2 == 0) to Channel(peer, keyA) }
            val barrier = CyclicBarrier(attempts.size)
            val threads = attempts.map { (id, channel) -> Thread { barrier.await(); real.registry.registerForTest(id, channel) } }
            threads.forEach { it.start() }; threads.forEach { it.join(10_000) }
            assertFalse("iteration $i: deadlock?", threads.any { it.isAlive })
            assertEquals("iteration $i: one winner", 1, attempts.count { real.registry.state(it.first) == TlsAttemptState.Authenticated })
            assertTrue("iteration $i: every loser was closed exactly once", attempts.all { (id, c) -> (real.registry.state(id) == TlsAttemptState.Authenticated) == (c.closes.get() == 0) && c.closes.get() <= 1 })
        }
    }

    @Test fun forgetDuringRegistrationAndEndAndReconnectEndWithAConsistentRegistryTrustStoreAndSink() {
        repeat(200) { i ->
            val real = Real()
            val (first, firstChannel, firstId) = real.session()
            val id = real.attempt(true); val channel = Channel(peer, keyA)
            val barrier = CyclicBarrier(3)
            var second: TlsSession? = null
            val reconnect = Thread { barrier.await(); second = real.registry.registerForTest(id, channel) }
            val forget = Thread { barrier.await(); real.forgetFlow.run(peer) }
            val end = Thread { barrier.await(); first.close() }
            listOf(reconnect, forget, end).forEach { it.start() }; listOf(reconnect, forget, end).forEach { it.join(10_000) }
            assertFalse("iteration $i: deadlock?", reconnect.isAlive || forget.isAlive || end.isAlive)
            assertNull("iteration $i: the trust store forgot the peer", real.trust.identityKey(peer))
            assertFalse("iteration $i", first.isUsable || (second?.isUsable ?: false))
            assertEquals("iteration $i", 1, firstChannel.closes.get()); assertEquals("iteration $i", 1, channel.closes.get())
            for (sid in listOf(firstId, id)) {
                val e = real.sink.of(sid)
                assertTrue("iteration $i: $e", e.isEmpty() || e[0] == "R")
            }
        }
    }
}
