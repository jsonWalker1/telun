package dev.bridgey.android

import android.content.SharedPreferences
import dev.bridgey.core.tlsauth.AuthOutcome
import dev.bridgey.core.tlsauth.LocalReason
import java.io.File
import java.security.KeyPairGenerator
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.util.Base64
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * C2.3: L2 (the dispatch boundary: a received message becomes an application operation only while the trust behind the session holds, and guarded actions are one step with
 * Forget), L3 (no way into the registry except a finished tls.auth) and L4 (an Android revocation ledger that cannot be verified is not an empty one). Real trust registry,
 * ledger, TrustTransactions, DeviceForget, ForgetFlow and real threads; the interleavings are placed with latches and thread-state checks, never with sleeps.
 */
class TlsAuthorizationBoundaryTest {
    private val low = "00000000-0000-4000-8000-000000000001"
    private val peer = "abcdefab-1111-4aaa-8bbb-cccccccccccc"
    private val ownKey = ByteArray(65) { 5 }
    private val keyA = AndroidKeystoreIdentityKey.x963(KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair().public as ECPublicKey)
    private fun b64(bytes: ByteArray) = Base64.getEncoder().encodeToString(bytes)

    /** The semantics of the real SecureChannel: bytes that arrive before a receiver is installed are queued and flushed, in order, when it is. */
    private class Channel(override val peerDeviceId: String, override val peerIdentityKey: ByteArray) : TlsAuthenticatedChannel {
        override val connectionId: ByteArray = ByteArray(0)
        val closes = AtomicInteger()
        private val lock = Any()
        private var receiver: ((ByteArray) -> Unit)? = null
        private val queued = ArrayDeque<ByteArray>()
        override fun send(payload: ByteArray) {}
        override fun setReceiver(handler: (ByteArray) -> Unit) {
            synchronized(lock) { receiver = handler }
            while (true) { val next = synchronized(lock) { queued.removeFirstOrNull() } ?: break; handler(next) }
        }
        override fun onClosed(handler: () -> Unit) {}
        override fun close() { closes.incrementAndGet() }
        fun receive(bytes: ByteArray) { val r = synchronized(lock) { receiver.also { if (it == null) queued.addLast(bytes) } }; r?.invoke(bytes) }
    }

    private class Env {
        val trustPrefs = InMemoryPreferences()
        val ledgerPrefs = InMemoryPreferences()
        val ledger = RevocationLedger(ledgerPrefs, trustPrefs)
        val trust = AndroidTrustRegistry(trustPrefs, ledger)
        val deviceRegistry = DeviceRegistry(trust)
        val transactions = TrustTransactions(deviceRegistry)
        val deviceForget = DeviceForget(ledger, deviceRegistry, BridgeySettings(InMemoryPreferences(), "Phone")) { }
    }

    @Volatile private var identity: ByteArray? = ownKey

    private inner class Real {
        val env = Env()
        val registry: TlsConnectionRegistry
        val forgetFlow: ForgetFlow
        init {
            env.trust.save(peer, "Mac", b64(keyA))
            identity = ownKey
            registry = TlsConnectionRegistry.create(
                TlsConnectionRegistry.Environment(low, TlsPinDirectory(env.trust, env.ledger), TlsRevocationView(env.ledger), TlsIdentityLifecycle({ IdentityRead.Present(ownKey) }, { it() }, null), env.trust::trustGeneration), env.transactions,
            )
            forgetFlow = ForgetFlow(
                forget = { id -> env.transactions.underLock { env.deviceForget.forget(id) } },
                effects = ForgetFlow.Effects(cancelQrRepair = {}, resetDeviceState = {}, endSession = { registry.abort(it) }, report = { _, _ -> }),
            )
        }
        fun session(): Pair<TlsSession, Channel> {
            val id = registry.beginAttempt(false, null, ownKey) { }.also { registry.markAuthenticating(it) }
            val channel = Channel(peer, keyA)
            return registry.registerForTest(id, channel)!! to channel
        }
    }

    private fun awaitBlocked(thread: Thread) {
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
        while (thread.state != Thread.State.BLOCKED) { check(System.nanoTime() < deadline) { "thread never blocked" }; Thread.yield() }
    }

    // ---------- L2: dispatch boundary

    @Test fun dataThatWaitedInTheQueueIsAuthorizedWhenItIsDispatchedNotWhenItArrived() {
        val r = Real(); val (session, channel) = r.session()
        channel.receive(byteArrayOf(1)); channel.receive(byteArrayOf(2))      // received while the peer was trusted, no handler yet
        r.forgetFlow.run(peer)
        val delivered = AtomicInteger()
        session.setReceiver { _, _ -> delivered.incrementAndGet() }           // dispatch happens now, after Forget
        assertEquals(0, delivered.get())
    }

    @Test fun dataReceivedAfterForgetNeverReachesTheHandler() {
        val r = Real(); val (session, channel) = r.session()
        val delivered = AtomicInteger()
        session.setReceiver { _, _ -> delivered.incrementAndGet() }
        channel.receive(byteArrayOf(1))
        r.forgetFlow.run(peer)
        repeat(100) { channel.receive(byteArrayOf(2)) }
        assertEquals("only the message received before Forget", 1, delivered.get())
    }

    @Test fun theDispatchGateAloneRefusesDataAfterAForgetWhoseHookNeverRan() {
        val r = Real(); val (session, channel) = r.session()
        val delivered = AtomicInteger()
        session.setReceiver { _, _ -> delivered.incrementAndGet() }
        r.env.transactions.underLock { r.env.deviceForget.forget(peer) }          // no abort: the registry still holds the session
        channel.receive(byteArrayOf(1))
        assertEquals(0, delivered.get())
        assertEquals(1, channel.closes.get())
    }

    @Test fun aForgetInsideTheHandlerStopsTheQueuedMessagesBehindIt() {
        val r = Real(); val (session, channel) = r.session()
        repeat(5) { channel.receive(byteArrayOf(it.toByte())) }                // five messages queued before any handler
        val seen = mutableListOf<Byte>()
        session.setReceiver { bytes, _ -> seen += bytes[0]; if (bytes[0].toInt() == 1) r.forgetFlow.run(peer) }   // the second message triggers the Forget
        assertEquals("messages 0 and 1 were dispatched, 2..4 were not", listOf<Byte>(0, 1), seen)
    }

    @Test fun aHandlerThatAlreadyStartedFinishesAndItsLaterGuardedActionsDoNotRun() {
        val r = Real(); val (session, channel) = r.session()
        val started = CountDownLatch(1); val forgotten = CountDownLatch(1)
        val finished = AtomicInteger(); val guardedRuns = AtomicInteger(); var authorizedAfter: Boolean? = null
        session.setReceiver { _, op ->
            started.countDown(); forgotten.await(10, TimeUnit.SECONDS)
            authorizedAfter = op.isAuthorized
            assertNull(op.runGuarded { guardedRuns.incrementAndGet() })
            finished.incrementAndGet()                                       // the unguarded rest of an operation that started is not cancelled
        }
        val handlerThread = Thread { channel.receive(byteArrayOf(1)) }
        handlerThread.start(); assertTrue(started.await(10, TimeUnit.SECONDS))
        r.forgetFlow.run(peer)                                                // Forget completes while the handler runs
        forgotten.countDown(); handlerThread.join(10_000)
        assertEquals(false, authorizedAfter)
        assertEquals(0, guardedRuns.get())
        assertEquals("an operation that started runs to its end (documented)", 1, finished.get())
    }

    @Test fun aStaleOperationIsNeverReactivatedEvenByPairingTheSameKeyAgain() {
        val r = Real(); val (session, channel) = r.session()
        var op: TlsOperation? = null
        session.setReceiver { _, o -> op = o }
        channel.receive(byteArrayOf(1))
        val stale = op!!
        assertTrue(stale.isAuthorized)
        r.forgetFlow.run(peer)
        r.env.trust.replacePin(peer, null, b64(keyA), "Mac", 1L)               // the same key again
        repeat(3) { assertFalse(stale.isAuthorized); assertNull(stale.runGuarded { 1 }) }
    }

    @Test fun aGuardedActionAndForgetAreOneStepRelativeToEachOther() {
        // (a) Forget is inside its critical section when the action arrives: the action waits and then finds the peer forgotten.
        run {
            val r = Real(); val (session, channel) = r.session()
            var op: TlsOperation? = null
            session.setReceiver { _, o -> op = o }; channel.receive(byteArrayOf(1))
            val inForget = CountDownLatch(1); val release = CountDownLatch(1)
            val forget = Thread { r.env.transactions.underLock { inForget.countDown(); release.await(); r.env.deviceForget.forget(peer) } }
            forget.start(); assertTrue(inForget.await(10, TimeUnit.SECONDS))
            val ran = AtomicInteger(); var result: Int? = 0
            val action = Thread { result = op!!.runGuarded { ran.incrementAndGet() } }
            action.start(); awaitBlocked(action)
            release.countDown(); forget.join(); action.join()
            assertNull(result); assertEquals("the action never ran for a forgotten peer", 0, ran.get())
        }
        // (b) The action is inside its critical section when Forget arrives: Forget waits, so the action's effect happens BEFORE Forget returns.
        run {
            val r = Real(); val (session, channel) = r.session()
            var op: TlsOperation? = null
            session.setReceiver { _, o -> op = o }; channel.receive(byteArrayOf(1))
            val order = java.util.Collections.synchronizedList(mutableListOf<String>())
            val inAction = CountDownLatch(1); val release = CountDownLatch(1)
            val action = Thread { op!!.runGuarded { inAction.countDown(); release.await(); order += "action" } }
            action.start(); assertTrue(inAction.await(10, TimeUnit.SECONDS))
            val forget = Thread { r.forgetFlow.run(peer); order += "forget returned" }
            forget.start(); awaitBlocked(forget)
            release.countDown(); action.join(); forget.join()
            assertEquals(listOf("action", "forget returned"), order)
            assertNull("nothing runs after Forget returned", op!!.runGuarded { order += "late" })
            assertEquals(listOf("action", "forget returned"), order)
        }
    }

    @Test fun noNewSideEffectAfterForgetHasCompleted() {
        val r = Real(); val (session, channel) = r.session()
        val effects = AtomicInteger()
        session.setReceiver { _, op -> op.runGuarded { effects.incrementAndGet() } }
        channel.receive(byteArrayOf(1))
        assertEquals(1, effects.get())
        r.forgetFlow.run(peer)
        repeat(100) { channel.receive(byteArrayOf(2)) }
        assertEquals(1, effects.get())
    }

    // ---------- L3: no side entrance

    private val mainSources: List<File> by lazy {
        val root = File(System.getProperty("user.dir"), "src/main/java")
        assertTrue("source root found: $root", root.isDirectory)
        root.walkTopDown().filter { it.isFile && it.extension == "kt" }.toList()
    }

    @Test fun onlyTheCoreAdapterImplementsTheChannelInterfaceInProduction() {
        val implementers = mainSources.flatMap { f -> f.readLines().filter { Regex("""(class|object)\s+\w+.*:.*\bTlsAuthenticatedChannel\b""").containsMatchIn(it) }.map { f.name + ": " + it.trim() } }
        assertEquals(implementers.toString(), 1, implementers.size)
        assertTrue(implementers[0], implementers[0].contains("CoreChannel(private val channel: ClaimedChannel)"))
    }

    @Test fun noProductionSourceUsesTheRegistryTestEntry() {
        val offenders = mainSources.filter { it.name != "TlsConnectionRegistry.kt" && it.readText().contains("registerForTest") }.map { it.name }
        assertTrue(offenders.toString(), offenders.isEmpty())
    }

    @Test fun theOnlyNonPrivateRegistryEntriesThatTakeAChannelAreTheTestEntry() {
        val entries = TlsConnectionRegistry::class.java.declaredMethods.filter { m -> m.parameterTypes.any { it == TlsAuthenticatedChannel::class.java } && !m.isSynthetic && !java.lang.reflect.Modifier.isPrivate(m.modifiers) }
        assertTrue(entries.map { it.name }.toString(), entries.all { it.name.startsWith("registerForTest") })
    }

    @Test fun aFailedOrSilentOutcomeEndsTheAttemptAndPublishesNothing() {
        val r = Real()
        val a = r.registry.beginAttempt(false, null, ownKey) { }.also { r.registry.markAuthenticating(it) }
        r.registry.completionFor(a)(AuthOutcome.ClosedSilently(LocalReason.TIMEOUT))
        assertEquals(TlsAttemptState.Rejected(TlsEnd.AUTHENTICATION_FAILED), r.registry.state(a))
        val b = r.registry.beginAttempt(false, null, ownKey) { }
        assertNull(r.registry.complete(b, AuthOutcome.ClosedSilently(LocalReason.PEER_CLOSED)))
        assertEquals(TlsAttemptState.Rejected(TlsEnd.AUTHENTICATION_FAILED), r.registry.state(b))
    }

    // ---------- L4: a ledger that cannot be verified is not an empty ledger

    private fun ledger(markers: SharedPreferences? = InMemoryPreferences(), prefs: SharedPreferences = InMemoryPreferences()) = RevocationLedger(prefs, markers) to prefs

    @Test fun aFreshInstallInitializesTheLedgerAndIsKnownAndEmpty() {
        val (ledger, prefs) = ledger()
        assertEquals(RevocationLedger.LedgerState.Known(emptySet()), ledger.state())
        assertEquals("v1", prefs.getString("ledger.sentinel", null))
        assertFalse(ledger.isPending(peer))
    }

    @Test fun anUpgradeFromABuildWithoutASentinelAdoptsTheLegacyEntriesExplicitly() {
        val prefs = InMemoryPreferences(); prefs.edit().putLong("revoked.$peer", 5L).commit()
        val ledger = RevocationLedger(prefs, InMemoryPreferences())
        assertEquals(RevocationLedger.LedgerState.Known(setOf(peer)), ledger.state())
        assertTrue(ledger.isPending(peer))
    }

    @Test fun aLedgerThatLostItsSentinelIsUnknownAndBlocksEverything() {
        val markers = InMemoryPreferences(); val (ledger, prefs) = ledger(markers)
        assertTrue(ledger.begin(peer))
        prefs.edit().clear().commit()                                            // the file was lost or emptied
        assertTrue(ledger.state() is RevocationLedger.LedgerState.Unknown)
        assertTrue("every device is pending while the state is unknown", ledger.isPending(peer) && ledger.isPending("22222222-2222-4222-8222-222222222222"))
        assertFalse("nothing can begin", ledger.begin("33333333-3333-4333-8333-333333333333"))
        assertFalse("nothing can complete", ledger.complete(peer))
    }

    @Test fun aCorruptSentinelAnAlienEntryAndAnUnreadableFileAreUnknown() {
        val (l1, p1) = ledger(); l1.state(); p1.edit().putString("ledger.sentinel", "v2").commit()
        assertTrue(l1.state() is RevocationLedger.LedgerState.Unknown)
        val (l2, p2) = ledger(); l2.state(); p2.edit().putString("revoked.$peer", "not a time").commit()
        assertTrue(l2.state() is RevocationLedger.LedgerState.Unknown)
        val broken = object : SharedPreferences by InMemoryPreferences() { override fun getAll(): MutableMap<String, *> = throw IllegalStateException("corrupt xml") }
        assertTrue(RevocationLedger(broken, InMemoryPreferences()).state() is RevocationLedger.LedgerState.Unknown)
    }

    @Test fun anInterruptedForgetIsStillPendingAfterARestartAndOnlyAfterItsOwnCompletion() {
        val markers = InMemoryPreferences(); val prefs = InMemoryPreferences()
        assertTrue(RevocationLedger(prefs, markers).begin(peer))                 // the process dies here
        val restarted = RevocationLedger(prefs, markers)
        assertEquals(RevocationLedger.LedgerState.Known(setOf(peer)), restarted.state())
        assertTrue(restarted.complete(peer)); assertFalse(restarted.isPending(peer))
    }

    @Test fun aWriteInterruptedBetweenTheSentinelAndTheMarkerHealsOnTheNextRead() {
        val markers = InMemoryPreferences(); val prefs = InMemoryPreferences()
        val failingMarker = object : SharedPreferences by markers {
            override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor by markers.edit() {
                override fun putBoolean(key: String, value: Boolean): SharedPreferences.Editor = this    // keep the chain on this editor, whose commit fails
                override fun commit() = false
            }
        }
        assertTrue("the first read cannot finish initializing", RevocationLedger(prefs, failingMarker).state() is RevocationLedger.LedgerState.Unknown)
        assertEquals("sentinel was written first", "v1", prefs.getString("ledger.sentinel", null))
        assertEquals(RevocationLedger.LedgerState.Known(emptySet()), RevocationLedger(prefs, markers).state())
        assertTrue(markers.getBoolean("ledger.sentinel.expected", false))
    }

    @Test fun aRestoredLedgerWithoutItsMarkerIsKnownAndRewritesTheMarker() {
        val prefs = InMemoryPreferences(); RevocationLedger(prefs, InMemoryPreferences()).state()
        val freshMarkers = InMemoryPreferences()                                   // the trust file was wiped: there are no pins to protect
        assertEquals(RevocationLedger.LedgerState.Known(emptySet()), RevocationLedger(prefs, freshMarkers).state())
        assertTrue(freshMarkers.getBoolean("ledger.sentinel.expected", false))
    }

    @Test fun anUnknownLedgerBlocksTlsRegistrationAndEndsLiveSessionsAtTheGate() {
        val r = Real(); val (session, channel) = r.session()
        assertTrue(session.isUsable)
        r.env.ledgerPrefs.edit().clear().commit()                                  // the ledger file is lost while a session is live
        assertFalse("the gate: the pin is hidden while nothing can be verified", session.isUsable)
        assertEquals(1, channel.closes.get())
        val id = r.registry.beginAttempt(false, null, ownKey) { }.also { r.registry.markAuthenticating(it) }
        val late = Channel(peer, keyA)
        assertNull(r.registry.registerForTest(id, late))
        assertEquals(TlsAttemptState.Rejected(TlsEnd.REVOKED), r.registry.state(id))
        assertEquals(1, late.closes.get())
    }

    @Test fun aForgetThatCannotBeRecordedIsNotStartedAndTheDeviceIsNotReportedForgotten() {
        val r = Real()
        r.env.ledgerPrefs.edit().clear().commit()
        assertEquals(DeviceForget.Result.NotStarted, r.env.deviceForget.forget(peer))
    }

    @Test fun recoveryNeedsEveryPinRemovedFirstAndIsExplicit() {
        val markers = InMemoryPreferences(); val (ledger, prefs) = ledger(markers)
        ledger.begin(peer); prefs.edit().clear().commit()
        assertTrue(ledger.state() is RevocationLedger.LedgerState.Unknown)
        assertFalse("pins could not be removed: still unknown", ledger.recover { false })
        assertTrue(ledger.state() is RevocationLedger.LedgerState.Unknown)
        var order = ""
        assertTrue(ledger.recover { order += "pins;"; true })
        assertEquals(RevocationLedger.LedgerState.Known(emptySet()), ledger.state())
        assertEquals("pins;", order)
    }

    @Test fun androidV1AlsoFailsClosedWhileTheLedgerIsUnknownLikeTheMac() {
        val r = Real()
        assertNotNull(r.env.trust.identityKey(peer))
        r.env.ledgerPrefs.edit().clear().commit()
        assertNull("no pin is exposed while revocations cannot be verified (macOS: revocationsUnreadable)", r.env.trust.identityKey(peer))
    }
}
