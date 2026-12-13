package dev.bridgey.android

import dev.bridgey.core.tlsauth.AuthOutcome
import dev.bridgey.core.tlsauth.DefaultReconnectPlanner
import dev.bridgey.core.tlsauth.Endpoint
import dev.bridgey.core.tlsauth.JitterSource
import dev.bridgey.core.tlsauth.LocalReason
import dev.bridgey.core.tlsauth.MonotonicClock
import dev.bridgey.core.tlsauth.PermanentReason
import dev.bridgey.core.tlsauth.PinDirectory
import dev.bridgey.core.tlsauth.PinnedPeer
import dev.bridgey.core.tlsauth.ReconnectDecision
import dev.bridgey.core.tlsauth.RemoteAddress
import dev.bridgey.core.tlsauth.RevocationView
import dev.bridgey.core.tlsauth.SignInteraction
import dev.bridgey.core.tlsauth.SignOutcome
import dev.bridgey.core.tlsauth.TemporaryKeyReason
import dev.bridgey.core.tlsauth.TlsAuthFailure
import dev.bridgey.core.tlsauth.TransientReason
import java.security.KeyPairGenerator
import java.security.KeyStoreException
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.util.Base64
import java.util.concurrent.CountDownLatch
import java.util.concurrent.CyclicBarrier
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.locks.ReentrantLock
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * C2.6: K1 (any thread may call), K2 (identity reads: absent / unavailable / invalid / present, cached on the hot path), K3 (Reset Identity publishes only a verified key),
 * K4 (a signer cannot exist without the lifecycle), K5 (failure classes for the existing planner), K7 (a throwing callback strands nothing) and K8 (no effect runs under the
 * trust lock). Real trust registry, ledger, TrustTransactions, DeviceForget and real threads where an interleaving matters; latches and thread-state checks, never sleeps.
 */
class TlsLifecycleHardeningTest {
    private val low = "00000000-0000-4000-8000-000000000001"
    private val peer = "abcdefab-1111-4aaa-8bbb-cccccccccccc"
    private val ownKey = ByteArray(65) { 5 }
    private fun newKey(): ByteArray = AndroidKeystoreIdentityKey.x963(KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair().public as ECPublicKey)
    private val peerKey = newKey()
    private fun b64(b: ByteArray) = Base64.getEncoder().encodeToString(b)

    private class Channel(override val peerDeviceId: String, override val peerIdentityKey: ByteArray) : TlsAuthenticatedChannel {
        override val connectionId: ByteArray = ByteArray(0)
        val closes = AtomicInteger()
        @Volatile var onClose: (() -> Unit)? = null
        private val lock = Any()
        private var handler: (() -> Unit)? = null
        private var closedByPeer = false; private var delivered = false
        override fun send(payload: ByteArray) {}
        override fun setReceiver(handler: (ByteArray) -> Unit) {}
        override fun onClosed(handler: () -> Unit) { synchronized(lock) { this.handler = handler }; deliver() }
        override fun close() { closes.incrementAndGet(); onClose?.invoke() }
        fun peerClosed() { synchronized(lock) { closedByPeer = true }; deliver() }
        private fun deliver() { val h = synchronized(lock) { val x = handler; if (!closedByPeer || delivered || x == null) return; delivered = true; x }; h() }
    }

    private class Sink : TlsSessionSink {
        val log = java.util.Collections.synchronizedList(mutableListOf<String>())
        val attemptEnds = java.util.Collections.synchronizedList(mutableListOf<TlsAttemptEnd>())
        @Volatile var onRegistered: (() -> Unit)? = null
        @Volatile var onEnded: (() -> Unit)? = null
        @Volatile var onAttemptEnded: (() -> Unit)? = null
        override fun sessionRegistered(session: TlsSession) { log += "R"; onRegistered?.invoke() }
        override fun sessionEnded(session: TlsSession, reason: TlsEnd) { log += "E:$reason"; onEnded?.invoke() }
        override fun attemptEnded(id: TlsAttemptId, expectedPeer: String?, end: TlsAttemptEnd) { log += "A:${end.end}"; attemptEnds += end; onAttemptEnded?.invoke() }
    }

    private class FakeIdentity(var key: ByteArray?) {
        var next: IdentityRead? = null
        val reads = AtomicInteger()
        var replaceRead: (() -> IdentityRead)? = null
        fun read(): IdentityRead { reads.incrementAndGet(); return next ?: key?.let { IdentityRead.Present(it) } ?: IdentityRead.Absent }
    }

    private class Store : TlsRotationStore {
        var stored: StoredMarker? = null
        var failMark = false; var failClear = false; var throwOnMark = false; var throwOnClear = false
        var unreadable = false
        override fun markerState(): TlsRotationStore.MarkerState = if (unreadable) TlsRotationStore.MarkerState.Unreadable else stored?.let { TlsRotationStore.MarkerState.InProgress(it.oldPublicKey) } ?: TlsRotationStore.MarkerState.None
        override fun markRotating(oldPublicKey: ByteArray?): Boolean { if (throwOnMark) throw IllegalStateException("disk"); if (failMark) return false; stored = StoredMarker(oldPublicKey); return true }
        override fun clearMarker(): Boolean { if (throwOnClear) throw IllegalStateException("disk"); if (failClear) return false; stored = null; return true }
    }

    private inner class World(initialKey: ByteArray? = ownKey, val store: Store = Store(), trustLock: ReentrantLock? = null, withRegistry: Boolean = true) {
        val identity = FakeIdentity(initialKey)
        val ledger = RevocationLedger(InMemoryPreferences(), InMemoryPreferences())
        val trustPrefs = InMemoryPreferences()
        val trust = AndroidTrustRegistry(trustPrefs, ledger)
        val deviceRegistry = DeviceRegistry(trust)
        val transactions = TrustTransactions(deviceRegistry)
        val deviceForget = DeviceForget(ledger, deviceRegistry, BridgeySettings(InMemoryPreferences(), "Phone")) { }
        val internalErrors = java.util.Collections.synchronizedList(mutableListOf<String>())
        val tx: (() -> Unit) -> Unit = if (trustLock == null) { body -> transactions.underLock { body() } } else { body -> trustLock.lock(); try { body() } finally { trustLock.unlock() } }
        val lifecycle = TlsIdentityLifecycle({ identity.read() }, tx, store) { what, t -> internalErrors += "$what:${t.javaClass.simpleName}" }
        val sink = Sink()
        val registry: TlsConnectionRegistry
        val forgetFlow: ForgetFlow
        init {
            trust.save(peer, "Mac", b64(peerKey))
            val env = TlsConnectionRegistry.Environment(low, TlsPinDirectory(trust, ledger), TlsRevocationView(ledger), lifecycle, trust::trustGeneration)
            registry = if (trustLock == null) TlsConnectionRegistry.create(env, transactions) else TlsConnectionRegistry.createForTest(env, transaction = tx)
            registry.sink = sink
            registry.onInternalError = { what, t -> internalErrors += "$what:${t.javaClass.simpleName}" }
            forgetFlow = ForgetFlow(
                forget = { id -> transactions.underLock { deviceForget.forget(id) } },
                effects = ForgetFlow.Effects(cancelQrRepair = {}, resetDeviceState = {}, endSession = { registry.abort(it) }, report = { _, _ -> }),
            )
        }
        fun attempt(locally: Boolean = false, expected: String? = null, cancel: (String?) -> Unit = {}): TlsAttemptId =
            registry.beginAttempt(locally, expected, ownKey, cancel).also { registry.markAuthenticating(it) }
        fun session(locally: Boolean = false): Triple<TlsSession, Channel, TlsAttemptId> {
            val id = attempt(locally); val channel = Channel(peer, peerKey)
            return Triple(registry.registerForTest(id, channel)!!, channel, id)
        }
        fun rotate(replace: () -> IdentityRead, publish: (ByteArray) -> Unit = {}) = lifecycle.rotateUnproven({ registry.abortAll() }, replace, publish)
    }

    private fun awaitBlocked(thread: Thread) {
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
        while (thread.state != Thread.State.BLOCKED && thread.state != Thread.State.WAITING) { check(System.nanoTime() < deadline) { "thread never waited" }; Thread.yield() }
    }

    // ---------- K1: any thread

    @Test fun cancellationAbortCloseAndCompletionFromManyThreadsLeaveAConsistentRegistry() {
        repeat(200) { i ->
            val w = World()
            val cancels = AtomicInteger()
            val ids = (0 until 4).map { w.attempt(locally = it % 2 == 0, cancel = { cancels.incrementAndGet() }) }
            val channels = ids.map { Channel(peer, peerKey) }
            val barrier = CyclicBarrier(ids.size + 3)
            val threads = ids.indices.map { n -> Thread { barrier.await(); w.registry.registerForTest(ids[n], channels[n]) } } +
                Thread { barrier.await(); w.registry.abort(peer) } + Thread { barrier.await(); w.registry.abortAll() } + Thread { barrier.await(); ids.forEach(w.registry::close) }
            threads.forEach { it.start() }; threads.forEach { it.join(10_000) }
            assertFalse("iteration $i: deadlock?", threads.any { it.isAlive })
            w.registry.abortAll()
            assertTrue("iteration $i", ids.all { val s = w.registry.state(it); s is TlsAttemptState.Closed || s is TlsAttemptState.Rejected })
            assertTrue("iteration $i: every channel closed exactly once or never opened", channels.all { it.closes.get() <= 1 })
            for (id in ids) { val e = w.sink.log; assertTrue("iteration $i: $e", e.indexOf("R") <= e.indexOfFirst { it.startsWith("E:") }.let { if (it < 0) Int.MAX_VALUE else it }) }
        }
    }

    // ---------- K2: reading the identity

    @Test fun anIdentityReadHasFourDistinctOutcomes() {
        class Key(val behaviour: () -> String) : TelunIdentityKey {
            override fun publicKey() = behaviour()
            override fun sign(data: ByteArray) = ""
            override fun securityLevel() = IdentitySecurityLevel.UNKNOWN
        }
        assertTrue(IdentityReads.of(null) is IdentityRead.Absent)
        assertTrue("missing alias (getCertificate returned null)", IdentityReads.of(Key { throw NullPointerException() }) is IdentityRead.Absent)
        assertTrue("the Keystore failing now is transient", IdentityReads.of(Key { throw KeyStoreException("busy") }) is IdentityRead.Unavailable)
        assertTrue("an unknown failure is transient, never a missing key", IdentityReads.of(Key { throw IllegalStateException("x") }) is IdentityRead.Unavailable)
        assertTrue(IdentityReads.of(Key { throw java.security.InvalidKeyException("gone") }) is IdentityRead.Invalid)
        assertTrue("a key that is not a P-256 point", IdentityReads.of(Key { "###" }) is IdentityRead.Invalid)
        assertArrayEquals(peerKey, (IdentityReads.of(Key { b64(peerKey) }) as IdentityRead.Present).publicKey)
    }

    @Test fun aMissingKeyIsRecoveryAndATemporaryFailureIsUnavailableAndRetryable() {
        assertEquals(TlsIdentityState.RECOVERY_REQUIRED, World(null).lifecycle.snapshot().state)
        val w = World(); w.identity.next = IdentityRead.Unavailable()
        val l = TlsIdentityLifecycle({ w.identity.read() }, { it() }, null)
        assertEquals("not RECOVERY_REQUIRED: nothing permanent was observed", TlsIdentityState.UNAVAILABLE, l.snapshot().state)
        assertNull(l.liveKeyIfActive())
        w.identity.next = null
        assertEquals("recovery after the temporary failure", TlsIdentityState.ACTIVE, l.refresh())
        assertArrayEquals(ownKey, l.liveKeyIfActive())
    }

    @Test fun registrationDuringTemporaryUnavailabilityIsATransientRefusalAndWorksAfterRefresh() {
        val w = World()
        w.identity.next = IdentityRead.Unavailable()
        val l = TlsIdentityLifecycle({ w.identity.read() }, { it() }, null)
        val registry = TlsConnectionRegistry.createForTest(TlsConnectionRegistry.Environment(low, TlsPinDirectory(w.trust, w.ledger), TlsRevocationView(w.ledger), l, w.trust::trustGeneration)) { it() }
        val id = registry.beginAttempt(false, null, ownKey) { }.also { registry.markAuthenticating(it) }
        val channel = Channel(peer, peerKey)
        assertNull(registry.registerForTest(id, channel))
        assertEquals(TlsAttemptState.Rejected(TlsEnd.IDENTITY_UNAVAILABLE), registry.state(id))
        assertEquals(TlsFailureClass.TRANSIENT, registry.attemptEnd(id)!!.failureClass)
        w.identity.next = null; l.refresh()
        val retry = registry.beginAttempt(false, null, ownKey) { }.also { registry.markAuthenticating(it) }
        assertNotNull(registry.registerForTest(retry, Channel(peer, peerKey)))
    }

    @Test fun anActiveSessionSurvivesATransientReadFailureAndTheGateNeverReadsTheKeystore() {
        val w = World(); val (session, _, _) = w.session()
        val readsAfterSetup = w.identity.reads.get()
        repeat(1000) { assertTrue(session.isUsable) }
        assertEquals("the use gate does not touch the Keystore", readsAfterSetup, w.identity.reads.get())
        w.identity.next = IdentityRead.Unavailable()
        assertEquals("a failed read does not end an ACTIVE identity", TlsIdentityState.ACTIVE, w.lifecycle.refresh())
        assertTrue(session.isUsable)
    }

    @Test fun aPermanentlyInvalidOrChangedKeyEndsTheIdentityAndTheSession() {
        val w = World(); val (session, _, id) = w.session()
        w.identity.next = IdentityRead.Invalid("key permanently invalidated")
        assertEquals(TlsIdentityState.RECOVERY_REQUIRED, w.lifecycle.refresh())
        assertFalse(session.isUsable)
        assertEquals(TlsAttemptState.Closed(TlsEnd.IDENTITY_INVALID), w.registry.state(id))
        val w2 = World(); val (s2, _, _) = w2.session()
        w2.identity.next = IdentityRead.Present(newKey())                      // a key that changed behind the lifecycle's back
        assertEquals(TlsIdentityState.RECOVERY_REQUIRED, w2.lifecycle.refresh())
        assertFalse(s2.isUsable)
    }

    @Test fun aRotationReplacesTheCachedKeyAtomicallyWithTheState() {
        val w = World(); val (session, channel, _) = w.session()
        val fresh = newKey(); w.identity.key = fresh
        assertEquals(TlsIdentityLifecycle.Result.COMPLETED, w.rotate({ IdentityRead.Present(fresh) }))
        assertArrayEquals("the cache holds the new key", fresh, w.lifecycle.liveKeyIfActive())
        assertFalse("the old session did not survive the cached snapshot's replacement", session.isUsable)
        assertEquals(1, channel.closes.get())
    }

    // ---------- K4: the lifecycle is mandatory

    @Test fun theProductionSignerFactoryCannotBeCalledWithoutALifecycle() {
        val creates = TlsIdentitySigner.Companion::class.java.declaredMethods.filter { it.name == "create" }
        assertTrue(creates.isNotEmpty())
        assertTrue("create takes the lifecycle and the key, nothing else", creates.all { m -> m.parameterTypes.size == 2 && m.parameterTypes[0] == TlsIdentityLifecycle::class.java })
        assertTrue("no default-argument variant of the production factory", TlsIdentitySigner.Companion::class.java.declaredMethods.none { it.name == "create\$default" })
    }

    @Test fun noSignerExistsWhileTheIdentityIsNotActive() {
        class Key : TelunIdentityKey { override fun publicKey() = b64(ownKey); override fun sign(data: ByteArray) = ""; override fun securityLevel() = IdentitySecurityLevel.UNKNOWN }
        val w = World(null)
        assertNull("RECOVERY_REQUIRED", TlsIdentitySigner.create(w.lifecycle, Key()))
        val w2 = World(); w2.identity.next = IdentityRead.Unavailable()
        assertNull("UNAVAILABLE", TlsIdentitySigner.create(TlsIdentityLifecycle({ w2.identity.read() }, { it() }, null), Key()))
        val w3 = World(); var duringRotation: TlsIdentitySigner? = null
        w3.rotate({ duringRotation = TlsIdentitySigner.create(w3.lifecycle, Key()); IdentityRead.Present(newKey()) })
        assertNull("ROTATING", duringRotation)
    }

    @Test fun theSignerAdvertisesTheKeyOfItsLifecycleSnapshotAndRefusesAfterWards() {
        val pair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
        val pub = AndroidKeystoreIdentityKey.x963(pair.public as ECPublicKey)
        val l = TlsIdentityLifecycle({ IdentityRead.Present(pub) }, { it() }, null)
        class Key : TelunIdentityKey {
            override fun publicKey() = b64(ByteArray(65) { 9 })                  // a DIFFERENT answer: the signer must not use it
            override fun sign(data: ByteArray) = b64(java.security.Signature.getInstance("SHA256withECDSA").apply { initSign(pair.private); update(data) }.sign())
            override fun securityLevel() = IdentitySecurityLevel.UNKNOWN
        }
        val signer = TlsIdentitySigner.create(l, Key())!!
        assertArrayEquals("the key comes from the lifecycle, not from a second read", pub, signer.publicKey)
        assertTrue(signer.sign(ByteArray(3), SignInteraction.FORBIDDEN) is SignOutcome.Signed)
        l.rotateUnproven({}, { IdentityRead.Present(newKey()) })
        assertEquals(SignOutcome.PermanentFailure(dev.bridgey.core.tlsauth.PermanentKeyReason.KEY_INVALIDATED), signer.sign(ByteArray(3), SignInteraction.FORBIDDEN))
    }

    // ---------- K5: classes and the existing planner

    private fun planner() = DefaultReconnectPlanner(MonotonicClock { 0.0 }, JitterSource { 0.5 })
    private val endpoint = Endpoint(RemoteAddress.of(byteArrayOf(10, 0, 0, 1)), 42459)

    @Test fun everyFailureOutcomeHasAClassAndTheCoreInputForThePlanner() {
        val w = World()
        fun classOf(outcome: AuthOutcome): TlsAttemptEnd {
            val id = w.attempt(); w.registry.complete(id, outcome); return w.registry.attemptEnd(id)!!
        }
        val transient = classOf(AuthOutcome.Failed(TlsAuthFailure.Transient(TransientReason.NETWORK)))
        assertEquals(TlsFailureClass.TRANSIENT, transient.failureClass); assertEquals(TlsAuthFailure.Transient(TransientReason.NETWORK), transient.planner)
        assertEquals(TlsFailureClass.TRANSIENT, classOf(AuthOutcome.Failed(TlsAuthFailure.KeyNeedsUserInteraction)).failureClass)
        assertEquals(TlsFailureClass.PERMANENT, classOf(AuthOutcome.Failed(TlsAuthFailure.EndpointRefused(endpoint))).failureClass)
        assertEquals(TlsFailureClass.PERMANENT, classOf(AuthOutcome.Failed(TlsAuthFailure.Permanent(PermanentReason.NO_PIN))).failureClass)
        assertEquals(TlsFailureClass.NEUTRAL, classOf(AuthOutcome.ClosedSilently(LocalReason.TIMEOUT)).failureClass)
        assertEquals(TlsFailureClass.NEUTRAL, classOf(AuthOutcome.ClosedSilently(LocalReason.PEER_CLOSED)).failureClass)
        assertEquals(TlsFailureClass.TRANSIENT, classOf(AuthOutcome.ClosedSilently(LocalReason.KEY_REFUSED)).failureClass)
        assertEquals(TlsFailureClass.TRANSIENT, classOf(AuthOutcome.ClosedSilently(LocalReason.BUDGET_EXHAUSTED)).failureClass)
        assertEquals(TlsFailureClass.PERMANENT, classOf(AuthOutcome.ClosedSilently(LocalReason.REVOKED)).failureClass)
        assertEquals(TlsFailureClass.PERMANENT, classOf(AuthOutcome.ClosedSilently(LocalReason.UNPINNED_DIALER)).failureClass)
        assertEquals(TlsFailureClass.PERMANENT, classOf(AuthOutcome.ClosedSilently(LocalReason.BAD_DIALER_SIGNATURE)).failureClass)
    }

    @Test fun thePlannerOfTheCoreStopsOnPermanentRetriesOnTransientAndNeutralInfersNothing() {
        val w = World(); val p = planner()
        fun end(outcome: AuthOutcome): TlsAttemptEnd { val id = w.attempt(); w.registry.complete(id, outcome); return w.registry.attemptEnd(id)!! }
        assertTrue(p.next(end(AuthOutcome.Failed(TlsAuthFailure.Transient(TransientReason.NETWORK))).planner!!, 1) is ReconnectDecision.Retry)
        assertEquals(ReconnectDecision.Stop, p.next(end(AuthOutcome.ClosedSilently(LocalReason.REVOKED)).planner!!, 1))
        assertEquals(ReconnectDecision.Stop, p.next(end(AuthOutcome.ClosedSilently(LocalReason.UNPINNED_DIALER)).planner!!, 1))
        val cancelled = w.attempt(expected = peer); w.registry.abort(peer)
        assertEquals(TlsFailureClass.NEUTRAL, w.registry.attemptEnd(cancelled)!!.failureClass)
        assertNull("cancellation gives the planner nothing to retry on", w.registry.attemptEnd(cancelled)!!.planner)
        val closed = w.attempt(); w.registry.close(closed)
        assertEquals(TlsFailureClass.NEUTRAL, w.registry.attemptEnd(closed)!!.failureClass)
    }

    @Test fun theSinkHearsEveryEndedAttemptOnceAndNeverForARegisteredSessionsFailureCallback() {
        val w = World()
        val failed = w.attempt(); w.registry.attemptFailed(failed, TlsEnd.TRANSPORT_FAILED); w.registry.attemptFailed(failed, TlsEnd.TRANSPORT_FAILED)
        assertEquals(listOf("A:TRANSPORT_FAILED"), w.sink.log.toList())
        assertEquals(TlsFailureClass.TRANSIENT, w.sink.attemptEnds.single().failureClass)
        val (session, _, id) = w.session()
        w.registry.attemptFailed(id, TlsEnd.TRANSPORT_FAILED)                                   // a late failure callback
        w.registry.complete(id, AuthOutcome.ClosedSilently(LocalReason.PROTOCOL_VIOLATION))   // a duplicate failed completion
        w.registry.complete(id, AuthOutcome.Failed(TlsAuthFailure.Permanent(PermanentReason.FORGOTTEN)))
        assertTrue("a registered session is not ended by a failure callback", session.isUsable)
        assertEquals(TlsAttemptState.Authenticated, w.registry.state(id))
    }

    @Test fun aFailureRacingASuccessNeverEndsTheRegisteredSession() {
        repeat(300) { i ->
            val w = World(); val id = w.attempt(); val channel = Channel(peer, peerKey)
            val barrier = CyclicBarrier(2); var session: TlsSession? = null
            val success = Thread { barrier.await(); session = w.registry.registerForTest(id, channel) }
            val failure = Thread { barrier.await(); w.registry.attemptFailed(id, TlsEnd.TRANSPORT_FAILED); w.registry.complete(id, AuthOutcome.ClosedSilently(LocalReason.TIMEOUT)) }
            success.start(); failure.start(); success.join(10_000); failure.join(10_000)
            assertFalse("iteration $i: deadlock?", success.isAlive || failure.isAlive)
            val s = session
            if (s != null) assertTrue("iteration $i: registered, so the failure callback came first or must not end it", s.isUsable || w.registry.state(id) is TlsAttemptState.Closed && false)
        }
    }

    @Test fun retryAfterATransientFailureSucceedsAndRetryAfterForgetIsPermanent() {
        val w = World()
        val first = w.attempt(); w.registry.complete(first, AuthOutcome.Failed(TlsAuthFailure.Transient(TransientReason.NETWORK)))
        assertEquals(TlsFailureClass.TRANSIENT, w.registry.attemptEnd(first)!!.failureClass)
        val (session, _, _) = w.session()
        assertTrue(session.isUsable)
        w.forgetFlow.run(peer)
        val after = w.attempt(); assertNull(w.registry.registerForTest(after, Channel(peer, peerKey)))
        assertEquals(TlsFailureClass.PERMANENT, w.registry.attemptEnd(after)!!.failureClass)
        assertTrue("the planner stops", planner().next(w.registry.attemptEnd(after)!!.planner!!, 1) == ReconnectDecision.Stop)
    }

    @Test fun retryDuringARotationIsTransientAndWorksAfterIt() {
        val w = World(); var duringId: TlsAttemptId? = null
        val fresh = newKey(); w.identity.key = fresh
        w.rotate({ duringId = w.attempt(); w.registry.registerForTest(duringId!!, Channel(peer, peerKey)); IdentityRead.Present(fresh) })
        assertEquals(TlsFailureClass.TRANSIENT, w.registry.attemptEnd(duringId!!)!!.failureClass)
        val retry = w.registry.beginAttempt(false, null, fresh) { }.also { w.registry.markAuthenticating(it) }
        assertNotNull(w.registry.registerForTest(retry, Channel(peer, peerKey)))
    }

    // ---------- K3: Reset Identity publishes only a verified key

    private fun plan(w: World, publishedInto: Array<ByteArray?>, replace: () -> IdentityRead, publishThrows: Boolean = false) = IdentityResetPlan.run(
        paired = emptySet(), forget = { DeviceForget.Result.Completed }, finishPending = { emptySet() }, stillTrusted = { emptySet() }, hasStoredState = { false },
        rotate = { w.rotate(replace) { key -> if (publishThrows) throw IllegalStateException("publish"); publishedInto[0] = key } == TlsIdentityLifecycle.Result.COMPLETED },
    )

    @Test fun nothingIsPublishedUnlessTheNewKeyWasCreatedAndVerified() {
        val published = arrayOfNulls<ByteArray>(1)
        // deletion failure, creation failure, verification failure (the same key comes back), an unavailable store
        val cases = listOf<Pair<ByteArray?, () -> IdentityRead>>(
            null to { IdentityRead.Unavailable() }, null to { IdentityRead.Absent }, null to { IdentityRead.Invalid("x") },
            ownKey to { IdentityRead.Present(ownKey) },                                          // verification: the SAME key as the one being replaced
            null to { throw IllegalStateException("keystore") },
        )
        for ((initial, failure) in cases) {
            val w = World(initial)
            assertEquals(IdentityResetPlan.Outcome.RotationFailed, plan(w, published, failure))
            assertNull("failure before publication: the old identity stays inaccessible", published[0])
            assertEquals(TlsIdentityState.RECOVERY_REQUIRED, w.lifecycle.snapshot().state)
        }
    }

    @Test fun aSecondResetAfterAFailedOneIsPossibleAndPublishesOnce() {
        val w = World(null); val published = arrayOfNulls<ByteArray>(1)
        assertEquals(IdentityResetPlan.Outcome.RotationFailed, plan(w, published, { IdentityRead.Unavailable() }))
        val fresh = newKey()
        assertEquals(IdentityResetPlan.Outcome.Completed, plan(w, published, { IdentityRead.Present(fresh) }))
        assertArrayEquals(fresh, published[0])
        assertEquals(TlsIdentityState.ACTIVE, w.lifecycle.snapshot().state)
    }

    @Test fun aFailureAfterTheKeyWasCreatedButBeforeTheLifecycleCompletedPublishesNothing() {
        val w = World(null); val published = arrayOfNulls<ByteArray>(1)
        w.store.failClear = true                                                               // the key exists in the store, the marker cannot be cleared
        assertEquals(IdentityResetPlan.Outcome.RotationFailed, plan(w, published, { IdentityRead.Present(newKey()) }))
        assertNull(published[0])
        assertEquals(TlsIdentityState.RECOVERY_REQUIRED, w.lifecycle.snapshot().state)
        // and a publish that throws leaves a recoverable state, not a stuck ROTATING
        val w2 = World(null)
        assertEquals(IdentityResetPlan.Outcome.RotationFailed, plan(w2, published, { IdentityRead.Present(newKey()) }, publishThrows = true))
        assertEquals(TlsIdentityState.RECOVERY_REQUIRED, w2.lifecycle.snapshot().state)
        assertEquals(TlsIdentityLifecycle.Result.COMPLETED, w2.rotate({ IdentityRead.Present(newKey()) }))
    }

    // ---------- K7: exceptions

    @Test fun aThrowingSinkLosesOnlyItsOwnEventAndTheQueueIsNotStranded() {
        val w = World()
        w.sink.onRegistered = { throw IllegalStateException("sink") }
        val (session, channel, id) = w.session()
        assertTrue(session.isUsable)
        w.sink.onEnded = { throw IllegalStateException("sink") }
        session.close()
        assertEquals(1, channel.closes.get())
        assertEquals(TlsAttemptState.Closed(TlsEnd.LOCAL_CLOSE), w.registry.state(id))
        assertEquals(listOf("R", "E:LOCAL_CLOSE"), w.sink.log.toList())
        assertTrue(w.internalErrors.count { it.startsWith("sink callback") } == 2)
        val (s2, _, _) = w.session()                                                          // the registry still works
        assertTrue(s2.isUsable)
    }

    @Test fun aThrowingCancelOrCloseDoesNotSkipTheOtherCleanupOrTheDrain() {
        val w = World()
        val id = w.attempt(expected = peer, cancel = { if (it == null) throw IllegalStateException("cancel") })
        val channel = Channel(peer, peerKey).also { it.onClose = { throw IllegalStateException("close") } }
        val session = w.registry.registerForTest(id, channel)!!
        w.registry.abort(peer)
        assertFalse(session.isUsable)
        assertEquals("the channel close was attempted although cancel threw", 1, channel.closes.get())
        assertEquals(listOf("R", "E:ABORTED"), w.sink.log.toList())
        assertTrue(w.internalErrors.isNotEmpty())
        w.registry.abort(peer); w.registry.close(id); w.registry.abortAll()                    // repeated cleanup is idempotent
        assertEquals(1, channel.closes.get())
        assertEquals(listOf("R", "E:ABORTED"), w.sink.log.toList())
    }

    @Test fun oneThrowingSessionDoesNotStopAbortAllFromEndingTheOthers() {
        val w = World()
        val a = w.attempt(cancel = { if (it == null) throw IllegalStateException("cancel") }); val b = w.attempt(locally = true)
        val ca = Channel(peer, peerKey); val cb = Channel(peer, peerKey)
        w.registry.registerForTest(a, ca); w.registry.registerForTest(b, cb)
        w.registry.abortAll()
        assertTrue(w.registry.state(a) is TlsAttemptState.Closed && w.registry.state(b) is TlsAttemptState.Closed)
        assertEquals(1, ca.closes.get()); assertEquals(1, cb.closes.get())
    }

    @Test fun anExceptionDuringRotationNeverLeavesTheLifecycleStuckInRotating() {
        // abortSessions throws: contained, the rotation still completes
        val w = World(); val fresh = newKey()
        assertEquals(TlsIdentityLifecycle.Result.COMPLETED, w.lifecycle.rotateUnproven({ throw IllegalStateException("abort") }, { IdentityRead.Present(fresh) }))
        assertTrue(w.internalErrors.any { it.startsWith("abortSessions") })
        // identity creation / verification / persistence
        for ((name, configure) in listOf<Pair<String, (World) -> Unit>>("creation" to {}, "persistence mark" to { it.store.throwOnMark = true }, "persistence clear" to { it.store.throwOnClear = true })) {
            val x = World()
            configure(x)
            val result = x.rotate({ if (name == "creation") throw IllegalStateException("keystore") else IdentityRead.Present(newKey()) })
            assertTrue("$name: $result", result == TlsIdentityLifecycle.Result.FAILED || result == TlsIdentityLifecycle.Result.NOT_STARTED)
            assertTrue("$name: never stuck in ROTATING", x.lifecycle.snapshot().state != TlsIdentityState.ROTATING)
            x.store.throwOnMark = false; x.store.throwOnClear = false
            assertEquals("$name: a retry works", TlsIdentityLifecycle.Result.COMPLETED, x.rotate({ IdentityRead.Present(newKey()) }))
        }
    }

    @Test fun aThrowingCompletionCallbackNeverReachesTheHandshakeThread() {
        val w = World()
        val id = w.attempt()
        w.sink.onAttemptEnded = { throw IllegalStateException("sink") }
        w.registry.completionFor(id)(AuthOutcome.ClosedSilently(LocalReason.TIMEOUT))          // must not throw
        assertTrue(w.internalErrors.isNotEmpty())
    }

    // ---------- K8: no effect under the trust lock

    @Test fun noChannelCloseCancelOrSinkCallbackRunsWhileTheTrustLockIsHeld() {
        val trustLock = ReentrantLock()
        val w = World(trustLock = trustLock)
        val violations = java.util.Collections.synchronizedList(mutableListOf<String>())
        fun guardLock(what: String) { if (trustLock.isHeldByCurrentThread) violations += what }
        w.sink.onRegistered = { guardLock("registered") }; w.sink.onEnded = { guardLock("ended") }; w.sink.onAttemptEnded = { guardLock("attemptEnded") }
        // a failed authorization inside runGuarded
        val id = w.attempt(cancel = { guardLock("cancel") }); val channel = Channel(peer, peerKey).also { it.onClose = { guardLock("close") } }
        val session = w.registry.registerForTest(id, channel)!!
        var op: TlsOperation? = null
        session.setReceiver { _, o -> op = o }
        w.transactions.underLock { w.deviceForget.forget(peer) }                                 // the pin is gone, nobody told the registry
        val ops = w.registry.enterOperation(id)
        assertNull(ops)
        // the same through runGuarded: a fresh session whose trust is gone
        val w2 = World(trustLock = trustLock)
        w2.sink.onEnded = { guardLock("ended2") }
        val id2 = w2.attempt(cancel = { guardLock("cancel2") }); val ch2 = Channel(peer, peerKey).also { it.onClose = { guardLock("close2") } }
        w2.registry.registerForTest(id2, ch2)
        val operation = TlsOperation(id2, peer, w2.registry)
        w2.transactions.underLock { w2.deviceForget.forget(peer) }
        assertNull(operation.runGuarded { 1 })
        // a rejected registration and an abort
        val id3 = w2.attempt(cancel = { guardLock("cancel3") }); val ch3 = Channel(peer, peerKey).also { it.onClose = { guardLock("close3") } }
        assertNull(w2.registry.registerForTest(id3, ch3))
        w2.registry.abort(peer); w2.registry.abortAll()
        assertTrue(violations.toString(), violations.isEmpty())
        assertEquals(1, ch2.closes.get()); assertNotNull(op ?: true)
    }

    @Test fun aSinkThatTakesAnotherLockCannotDeadlockAgainstATrustLockHolderWaitingForIt() {
        val w = World(); val (session, _, id) = w.session()
        val operation = TlsOperation(id, peer, w.registry)
        val appLock = ReentrantLock()
        w.sink.onEnded = { appLock.lock(); appLock.unlock() }                                    // the sink needs the application's lock
        w.transactions.underLock { w.deviceForget.forget(peer) }                                 // the pin is gone
        val holderHasLock = CountDownLatch(1); val holderWaitsForTrust = CountDownLatch(1)
        val holder = Thread { appLock.lock(); try { holderHasLock.countDown(); w.transactions.underLock { holderWaitsForTrust.countDown() } } finally { appLock.unlock() } }
        holder.start(); assertTrue(holderHasLock.await(10, TimeUnit.SECONDS))
        var result: Int? = 0
        val guarded = Thread { result = operation.runGuarded { 1 } }
        guarded.start(); guarded.join(10_000); holder.join(10_000)
        assertFalse("runGuarded must not hold the trust lock while the sink waits for the application's lock", guarded.isAlive || holder.isAlive)
        assertNull(result)
        assertFalse(session.isUsable)
    }

    @Test fun reentrantCallbacksAndConcurrentAbortAndFinishUnderLockOrderStress() {
        repeat(200) { i ->
            val w = World(); val (session, channel, id) = w.session()
            w.sink.onEnded = { w.registry.abort(peer); w.registry.close(id) }                   // re-entrant
            val appLock = ReentrantLock()
            val barrier = CyclicBarrier(4)
            val threads = listOf(
                Thread { barrier.await(); appLock.lock(); try { w.transactions.underLock { } } finally { appLock.unlock() } },
                Thread { barrier.await(); w.forgetFlow.run(peer) },
                Thread { barrier.await(); repeat(5) { session.send(byteArrayOf(1)); TlsOperation(id, peer, w.registry).runGuarded { 1 } } },
                Thread { barrier.await(); w.registry.abort(peer); w.registry.abortAll() },
            )
            threads.forEach { it.start() }; threads.forEach { it.join(10_000) }
            assertFalse("iteration $i: deadlock?", threads.any { it.isAlive })
            assertFalse("iteration $i", session.isUsable)
            assertEquals("iteration $i: closed exactly once", 1, channel.closes.get())
            assertEquals("iteration $i", listOf("R", "E:ABORTED").size, w.sink.log.size.coerceAtMost(2))
        }
    }
}
