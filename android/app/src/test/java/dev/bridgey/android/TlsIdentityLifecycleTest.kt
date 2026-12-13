package dev.bridgey.android

import dev.bridgey.core.tlsauth.PermanentKeyReason
import dev.bridgey.core.tlsauth.SignInteraction
import dev.bridgey.core.tlsauth.SignOutcome
import dev.bridgey.core.tlsauth.TemporaryKeyReason
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.Signature
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.util.Base64
import java.util.concurrent.CountDownLatch
import java.util.concurrent.CyclicBarrier
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * C2.4 (L1): the identity lifecycle against the TLS registry, the signer, Forget and a restart, with the real trust registry/ledger/TrustTransactions and real threads. The
 * Keystore itself exists only on a device, so "the key" is a JCA key pair held by a fake identity whose replacement can fail at each step.
 */
class TlsIdentityLifecycleTest {
    private val low = "00000000-0000-4000-8000-000000000001"
    private val peer = "abcdefab-1111-4aaa-8bbb-cccccccccccc"
    private val peerKey = pair()
    private fun pair(): KeyPair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
    private fun x963(p: KeyPair) = AndroidKeystoreIdentityKey.x963(p.public as ECPublicKey)
    private fun b64(b: ByteArray) = Base64.getEncoder().encodeToString(b)

    /** This device's identity: a key pair that can be replaced, with each step of the replacement able to fail. */
    private class FakeIdentity(var pair: KeyPair?) {
        @Volatile var key: ByteArray? = pair?.let { AndroidKeystoreIdentityKey.x963(it.public as ECPublicKey) }
        var failBeforeDelete = false; var failAfterDelete = false
        val replaceCalls = AtomicInteger()
        var inReplace: (() -> Unit)? = null
        fun read(): IdentityRead = key?.let { IdentityRead.Present(it) } ?: IdentityRead.Absent
        fun replace(): IdentityRead {
            replaceCalls.incrementAndGet()
            inReplace?.invoke()
            if (failBeforeDelete) return IdentityRead.Unavailable()
            pair = null; key = null                               // the old key is removed
            if (failAfterDelete) return IdentityRead.Unavailable()
            val fresh = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
            pair = fresh; key = AndroidKeystoreIdentityKey.x963(fresh.public as ECPublicKey)
            return read()
        }
        fun signer(message: ByteArray): IdentitySignOutcome =
            IdentitySignOutcome.Signed(Signature.getInstance("SHA256withECDSA").apply { initSign(pair!!.private); update(message) }.sign())
    }

    private class Store : TlsRotationStore {
        var stored: StoredMarker? = null
        var failMark = false; var failClear = false
        var unreadable = false
        override fun markerState(): TlsRotationStore.MarkerState = if (unreadable) TlsRotationStore.MarkerState.Unreadable else stored?.let { TlsRotationStore.MarkerState.InProgress(it.oldPublicKey) } ?: TlsRotationStore.MarkerState.None
        override fun markRotating(oldPublicKey: ByteArray?): Boolean { if (failMark) return false; stored = StoredMarker(oldPublicKey); return true }
        override fun clearMarker(): Boolean { if (failClear) return false; stored = null; return true }
    }

    private class Channel(override val peerDeviceId: String, override val peerIdentityKey: ByteArray) : TlsAuthenticatedChannel {
        override val connectionId: ByteArray = ByteArray(0)
        val closes = AtomicInteger()
        override fun send(payload: ByteArray) {}
        override fun setReceiver(handler: (ByteArray) -> Unit) {}
        override fun onClosed(handler: () -> Unit) {}
        override fun close() { closes.incrementAndGet() }
    }
    private class Sink : TlsSessionSink {
        val log = java.util.Collections.synchronizedList(mutableListOf<String>())
        override fun sessionRegistered(session: TlsSession) { log += "R" }
        override fun sessionEnded(session: TlsSession, reason: TlsEnd) { log += "E:$reason" }
    }

    private inner class World(key: KeyPair? = pair(), val store: Store = Store()) {
        val identity = FakeIdentity(key)
        val trustPrefs = InMemoryPreferences()
        val ledger = RevocationLedger(InMemoryPreferences(), trustPrefs)
        val trust = AndroidTrustRegistry(trustPrefs, ledger)
        val deviceRegistry = DeviceRegistry(trust)
        val transactions = TrustTransactions(deviceRegistry)
        val deviceForget = DeviceForget(ledger, deviceRegistry, BridgeySettings(InMemoryPreferences(), "Phone")) { }
        val lifecycle = TlsIdentityLifecycle({ identity.read() }, { body -> transactions.underLock { body() } }, store)
        val sink = Sink()
        val registry: TlsConnectionRegistry
        val forgetFlow: ForgetFlow
        init {
            trust.save(peer, "Mac", b64(x963(peerKey)))
            registry = TlsConnectionRegistry.create(
                TlsConnectionRegistry.Environment(low, TlsPinDirectory(trust, ledger), TlsRevocationView(ledger), lifecycle, trust::trustGeneration), transactions,
            ).also { it.sink = sink }
            forgetFlow = ForgetFlow(
                forget = { id -> transactions.underLock { deviceForget.forget(id) } },
                effects = ForgetFlow.Effects(cancelQrRepair = {}, resetDeviceState = {}, endSession = { registry.abort(it) }, report = { _, _ -> }),
            )
        }
        fun attempt(): TlsAttemptId = registry.beginAttempt(false, null, identity.key ?: ByteArray(65), { }).also { registry.markAuthenticating(it) }
        fun session(): Triple<TlsSession, Channel, TlsAttemptId> {
            val id = attempt(); val channel = Channel(peer, x963(peerKey))
            return Triple(registry.registerForTest(id, channel)!!, channel, id)
        }
        fun signer(): TlsIdentitySigner = TlsIdentitySigner.createForTest(b64(identity.key!!), lifecycle) { identity.signer(it) }!!
        fun rotate(replace: () -> IdentityRead = identity::replace) = lifecycle.rotateUnproven({ registry.abortAll() }, replace)
    }

    private fun awaitBlocked(thread: Thread) {
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
        while (thread.state != Thread.State.BLOCKED && thread.state != Thread.State.WAITING && thread.state != Thread.State.TIMED_WAITING) { check(System.nanoTime() < deadline) { "thread never waited" }; Thread.yield() }
    }

    private val message = "tls-auth-context".toByteArray()

    // ---------- states

    @Test fun theInitialStateFollowsTheKey() {
        assertEquals(TlsIdentityState.ACTIVE, World(pair()).lifecycle.snapshot().state)
        assertEquals("a lost identity needs the explicit Reset", TlsIdentityState.RECOVERY_REQUIRED, World(null).lifecycle.snapshot().state)
        assertNull(World(null).lifecycle.liveKeyIfActive())
    }

    @Test fun aResetFromALostIdentityReachesActiveWithANewKey() {
        val w = World(null)
        assertEquals(TlsIdentityLifecycle.Result.COMPLETED, w.rotate())
        assertEquals(TlsIdentityState.ACTIVE, w.lifecycle.snapshot().state)
        assertNotNull(w.lifecycle.liveKeyIfActive())
        assertNull("the marker is gone", w.store.stored)
    }

    // ---------- registration, use, signing during rotation

    @Test fun aRegistrationDuringTheReplacementIsRejectedAndAnExistingSessionEnds() {
        val w = World(); val (session, channel, id) = w.session()
        val lateChannel = Channel(peer, x963(peerKey)); var late: TlsAttemptId? = null
        var lateResult: TlsSession? = null; var usableDuring: Boolean? = null; var stateDuring: TlsIdentityState? = null
        w.identity.inReplace = {                                                      // the key is being replaced right now
            stateDuring = w.lifecycle.snapshot().state
            late = w.attempt()                                                         // an attempt that starts after every session was aborted
            lateResult = w.registry.registerForTest(late!!, lateChannel)
            usableDuring = session.isUsable
        }
        assertEquals(TlsIdentityLifecycle.Result.COMPLETED, w.rotate())
        assertEquals(TlsIdentityState.ROTATING, stateDuring)
        assertNull("no registration passes during the replacement", lateResult)
        assertEquals(TlsAttemptState.Rejected(TlsEnd.IDENTITY_ROTATING), w.registry.state(late!!))
        assertEquals(1, lateChannel.closes.get())
        assertEquals(false, usableDuring)
        assertEquals("the old session did not survive: ended once, by the abort", 1, channel.closes.get())
        assertFalse(session.isUsable)
        assertEquals(TlsAttemptState.Closed(TlsEnd.ABORTED), w.registry.state(id))
        // After the rotation the SAME world accepts a new attempt that started with the new key.
        val fresh = w.registry.beginAttempt(false, null, w.identity.key!!) { }.also { w.registry.markAuthenticating(it) }
        assertNotNull(w.registry.registerForTest(fresh, Channel(peer, x963(peerKey))))
    }

    @Test fun anAttemptThatStartedWithTheOldKeyCannotRegisterAfterTheRotation() {
        val w = World(); val old = w.attempt()
        assertEquals(TlsIdentityLifecycle.Result.COMPLETED, w.rotate())
        val channel = Channel(peer, x963(peerKey))
        assertNull(w.registry.registerForTest(old, channel))
        assertEquals(1, channel.closes.get())
    }

    @Test fun registrationRacingTheRotationNeverLeavesASessionOfTheOldIdentity() {
        repeat(300) { i ->
            val w = World(); val id = w.attempt(); val channel = Channel(peer, x963(peerKey))
            val barrier = CyclicBarrier(2); var session: TlsSession? = null
            val registration = Thread { barrier.await(); session = w.registry.registerForTest(id, channel) }
            val rotation = Thread { barrier.await(); w.rotate() }
            registration.start(); rotation.start(); registration.join(10_000); rotation.join(10_000)
            assertFalse("iteration $i: deadlock?", registration.isAlive || rotation.isAlive)
            assertEquals("iteration $i", TlsIdentityState.ACTIVE, w.lifecycle.snapshot().state)
            assertFalse("iteration $i: no session of the old identity", session?.isUsable ?: false)
            assertEquals("iteration $i: the channel is closed exactly once", 1, channel.closes.get())
        }
    }

    @Test fun signingDuringTheRotationIsRefusedAndASignatureStartedBeforeItIsDiscarded() {
        val w = World(); val signer = w.signer()
        assertTrue(signer.sign(message, SignInteraction.FORBIDDEN) is SignOutcome.Signed)
        var during: SignOutcome? = null
        w.identity.inReplace = { during = signer.sign(message, SignInteraction.FORBIDDEN) }
        assertEquals(TlsIdentityLifecycle.Result.COMPLETED, w.rotate())
        assertEquals(SignOutcome.TemporarilyUnavailable(TemporaryKeyReason.NOT_YET_AVAILABLE), during)
        // A signature that was already being made when the rotation started (and finished) is not returned.
        val w2 = World(); val started = CountDownLatch(1); val release = CountDownLatch(1)
        val slow = TlsIdentitySigner.createForTest(b64(w2.identity.key!!), w2.lifecycle) { started.countDown(); release.await(10, TimeUnit.SECONDS); w2.identity.signer(it) }!!
        var result: SignOutcome? = null
        val signing = Thread { result = slow.sign(message, SignInteraction.FORBIDDEN) }
        signing.start(); assertTrue(started.await(10, TimeUnit.SECONDS))
        // (the old pair signs, then the identity is replaced under it)
        val oldPair = w2.identity.pair
        val rotated = Thread { w2.rotate() }; rotated.start(); rotated.join(10_000)
        w2.identity.pair = oldPair                                                       // the in-flight operation still holds the old private key
        release.countDown(); signing.join(10_000)
        assertFalse("the in-flight signature is discarded", result is SignOutcome.Signed)
        assertEquals(SignOutcome.PermanentFailure(PermanentKeyReason.KEY_INVALIDATED), result)
    }

    @Test fun anOldSignerCannotSignAfterTheRotationAndANewOneAdvertisesAndSignsTheNewKey() {
        val w = World(); val old = w.signer(); val oldKey = old.publicKey.copyOf()
        assertEquals(TlsIdentityLifecycle.Result.COMPLETED, w.rotate())
        assertEquals(SignOutcome.PermanentFailure(PermanentKeyReason.KEY_INVALIDATED), old.sign(message, SignInteraction.FORBIDDEN))
        val fresh = w.signer()
        assertFalse("the new signer advertises the new key", fresh.publicKey.contentEquals(oldKey))
        assertArrayEquals(w.identity.key, fresh.publicKey)
        assertTrue(fresh.sign(message, SignInteraction.FORBIDDEN) is SignOutcome.Signed)
        assertNull("no signer while the identity changes", run { var s: TlsIdentitySigner? = null; w.identity.inReplace = { s = TlsIdentitySigner.createForTest(b64(oldKey), w.lifecycle) { w.identity.signer(it) } }; w.rotate(); s })
    }

    // ---------- concurrency of resets and Forget

    @Test fun twoConcurrentResetRequestsReplaceTheKeyOnce() {
        val w = World(); val inReplace = CountDownLatch(1); val release = CountDownLatch(1)
        w.identity.inReplace = { inReplace.countDown(); release.await(10, TimeUnit.SECONDS) }
        var first: TlsIdentityLifecycle.Result? = null
        val t = Thread { first = w.rotate() }; t.start(); assertTrue(inReplace.await(10, TimeUnit.SECONDS))
        assertEquals(TlsIdentityLifecycle.Result.ALREADY_ROTATING, w.rotate())
        release.countDown(); t.join(10_000)
        assertEquals(TlsIdentityLifecycle.Result.COMPLETED, first)
        assertEquals(1, w.identity.replaceCalls.get())
    }

    @Test fun aRotationRacingForgetDeadlocksNeverAndLeavesNothingUsable() {
        repeat(200) { i ->
            val w = World(); val (session, channel, _) = w.session()
            val barrier = CyclicBarrier(2)
            val rotation = Thread { barrier.await(); w.rotate() }
            val forget = Thread { barrier.await(); w.forgetFlow.run(peer) }
            rotation.start(); forget.start(); rotation.join(10_000); forget.join(10_000)
            assertFalse("iteration $i: deadlock?", rotation.isAlive || forget.isAlive)
            assertEquals("iteration $i", TlsIdentityState.ACTIVE, w.lifecycle.snapshot().state)
            assertFalse("iteration $i", session.isUsable)
            assertEquals("iteration $i", 1, channel.closes.get())
        }
    }

    // ---------- failures

    @Test fun aFailureToRemoveTheOldKeyEndsInRecoveryAndAnExplicitRetryCanSucceed() {
        val w = World(); val (session, _, _) = w.session()
        w.identity.failBeforeDelete = true
        assertEquals(TlsIdentityLifecycle.Result.FAILED, w.rotate())
        assertEquals("never back to ACTIVE with the old identity", TlsIdentityState.RECOVERY_REQUIRED, w.lifecycle.snapshot().state)
        assertNull(w.lifecycle.liveKeyIfActive())
        assertFalse(session.isUsable)
        assertNull(w.registry.registerForTest(w.attempt(), Channel(peer, x963(peerKey))))
        assertNotNull("the marker stays: the outcome is not proven", w.store.stored)
        w.identity.failBeforeDelete = false
        assertEquals(TlsIdentityLifecycle.Result.COMPLETED, w.rotate())
        assertEquals(TlsIdentityState.ACTIVE, w.lifecycle.snapshot().state)
    }

    @Test fun aFailureToCreateTheNewKeyEndsInRecovery() {
        val w = World(); w.identity.failAfterDelete = true
        assertEquals(TlsIdentityLifecycle.Result.FAILED, w.rotate())
        assertEquals(TlsIdentityState.RECOVERY_REQUIRED, w.lifecycle.snapshot().state)
        assertNull(w.identity.key)
        assertNull(w.lifecycle.liveKeyIfActive())
    }

    @Test fun aFailureToRecordTheIntentStartsNothing() {
        val w = World(); w.store.failMark = true
        assertEquals(TlsIdentityLifecycle.Result.NOT_STARTED, w.rotate())
        assertEquals(0, w.identity.replaceCalls.get())
        assertEquals("nothing changed", TlsIdentityState.ACTIVE, w.lifecycle.snapshot().state)
        assertNotNull(w.lifecycle.liveKeyIfActive())
    }

    @Test fun aFailureToSaveTheNewIdentityEndsInRecoveryAndARestartResolvesIt() {
        val w = World(); w.store.failClear = true
        assertEquals(TlsIdentityLifecycle.Result.FAILED, w.rotate())
        assertEquals(TlsIdentityState.RECOVERY_REQUIRED, w.lifecycle.snapshot().state)
        w.store.failClear = false
        // The application restarts: the marker is there, the key differs from the one recorded, so the new identity is ACTIVE and the marker is cleared.
        val restarted = TlsIdentityLifecycle({ w.identity.read() }, { it() }, w.store, prove = { IdentityProof.Outcome.PROVEN })
        assertEquals(TlsIdentityState.ACTIVE, restarted.snapshot().state)
        assertNull(w.store.stored)
    }

    @Test fun aRestartAfterAnInterruptedRotationResolvesOnlyWhenTheEvidenceIsUnambiguous() {
        val oldKey = x963(pair()); val newKey = x963(pair())
        fun restart(live: ByteArray?, marker: StoredMarker?): Pair<TlsIdentityState, Store> {
            val s = Store().also { it.stored = marker }
            return TlsIdentityLifecycle({ live?.let { IdentityRead.Present(it) } ?: IdentityRead.Absent }, { it() }, s, prove = { IdentityProof.Outcome.PROVEN }).snapshot().state to s
        }
        assertEquals("the same key: the rotation did not happen, and the identity is not proven", TlsIdentityState.RECOVERY_REQUIRED, restart(oldKey, StoredMarker(oldKey)).first)
        assertEquals("no key at all", TlsIdentityState.RECOVERY_REQUIRED, restart(null, StoredMarker(oldKey)).first)
        val (state, store) = restart(newKey, StoredMarker(oldKey))
        assertEquals("a different key exists: the rotation completed", TlsIdentityState.ACTIVE, state); assertNull(store.stored)
        assertEquals("the device had no key before and has one now", TlsIdentityState.ACTIVE, restart(newKey, StoredMarker(null)).first)
    }

    @Test fun noOldSessionSurvivesACompletedRotation() {
        val w = World()
        val attempts = listOf(false, true, false).map { locally -> w.registry.beginAttempt(locally, null, w.identity.key!!) { }.also { w.registry.markAuthenticating(it) } to Channel(peer, x963(peerKey)) }
        val sessions = attempts.mapNotNull { (id, channel) -> w.registry.registerForTest(id, channel) }
        assertEquals("one winner, the others were closed by arbitration", 1, sessions.count { it.isUsable })
        assertEquals(TlsIdentityLifecycle.Result.COMPLETED, w.rotate())
        assertTrue(sessions.none { it.isUsable })
        assertTrue("every channel is closed exactly once", attempts.all { it.second.closes.get() == 1 })
        assertEquals("every published session was ended", w.sink.log.count { it == "R" }, w.sink.log.count { it.startsWith("E:") })
    }
}
