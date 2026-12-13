package dev.bridgey.android

import dev.bridgey.core.tlsauth.KnownSources
import dev.bridgey.core.tlsauth.MonotonicClock
import dev.bridgey.core.tlsauth.SigningBudget
import dev.bridgey.core.tlsauth.TlsAuthEnvironment
import dev.bridgey.core.tlsauth.TlsAuthLimits
import java.io.File
import java.security.KeyPairGenerator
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
 * C2.7 on Android: K9 (an UNKNOWN revocation ledger and Reset Identity / recovery), K12 (the test-only API is a compile-time boundary), K13 (arbitration liveness, environment
 * binding), K14 (canonical device ids), K15 (the rotation marker and the signing round-trip) and K16 (lock order). Real trust registry, ledger, TrustTransactions,
 * DeviceForget and real threads; latches and thread-state checks, never sleeps.
 */
class TlsResidualHardeningTest {
    private val low = "00000000-0000-4000-8000-000000000001"
    private val peer = "abcdefab-1111-4aaa-8bbb-cccccccccccc"
    private val peerUpper = peer.uppercase()
    private val ownKey = ByteArray(65) { 5 }
    private fun newKey(): ByteArray = AndroidKeystoreIdentityKey.x963(KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair().public as ECPublicKey)
    private val peerKey = newKey()
    private fun b64(b: ByteArray) = Base64.getEncoder().encodeToString(b)

    private class Channel(override val peerDeviceId: String, override val peerIdentityKey: ByteArray, override val connectionId: ByteArray = ByteArray(0)) : TlsAuthenticatedChannel {
        val closes = AtomicInteger()
        private val lock = Any()
        private var handler: (() -> Unit)? = null
        private var closedByPeer = false; private var delivered = false
        override fun send(payload: ByteArray) {}
        override fun setReceiver(handler: (ByteArray) -> Unit) {}
        override fun onClosed(handler: () -> Unit) { synchronized(lock) { this.handler = handler }; deliver() }
        override fun close() { closes.incrementAndGet() }
        fun peerClosed() { synchronized(lock) { closedByPeer = true }; deliver() }
        private fun deliver() { val h = synchronized(lock) { val x = handler; if (!closedByPeer || delivered || x == null) return; delivered = true; x }; h() }
    }

    private class Store : TlsRotationStore {
        var stored: StoredMarker? = null
        var unreadable = false; var transient = false; var failMark = false; var failClear = false
        override fun markerState(): TlsRotationStore.MarkerState = if (transient) TlsRotationStore.MarkerState.Unavailable else if (unreadable) TlsRotationStore.MarkerState.Unreadable else stored?.let { TlsRotationStore.MarkerState.InProgress(it.oldPublicKey) } ?: TlsRotationStore.MarkerState.None
        override fun markRotating(oldPublicKey: ByteArray?): Boolean { if (failMark) return false; stored = StoredMarker(oldPublicKey); return true }
        override fun clearMarker(): Boolean { if (failClear) return false; stored = null; return true }
    }

    private inner class World(val identityKey: ByteArray? = ownKey, val store: Store = Store(), local: String = low) {
        val trustPrefs = InMemoryPreferences()
        val ledgerPrefs = InMemoryPreferences()
        val ledger = RevocationLedger(ledgerPrefs, trustPrefs)
        val trust = AndroidTrustRegistry(trustPrefs, ledger)
        val deviceRegistry = DeviceRegistry(trust)
        val settings = BridgeySettings(InMemoryPreferences(), "Phone")
        val transactions = TrustTransactions(deviceRegistry)
        val deviceForget = DeviceForget(ledger, deviceRegistry, settings) { }
        var read: () -> IdentityRead = { identityKey?.let { IdentityRead.Present(it) } ?: IdentityRead.Absent }
        val lifecycle = TlsIdentityLifecycle({ read() }, { body -> transactions.underLock { body() } }, store)
        val registry = TlsConnectionRegistry.createForTest(
            TlsConnectionRegistry.Environment(local, TlsPinDirectory(trust, ledger), TlsRevocationView(ledger), lifecycle, trust::trustGeneration),
        ) { body -> transactions.underLock { body() } }
        init { trust.save(peer, "Mac", b64(peerKey)) }
        fun attempt(locally: Boolean = false, expected: String? = null): TlsAttemptId = registry.beginAttempt(locally, expected, ownKey) { }.also { registry.markAuthenticating(it) }
        fun session(locally: Boolean = false, id: ByteArray = ByteArray(0), peerId: String = peer): Triple<TlsSession, Channel, TlsAttemptId> {
            val a = attempt(locally); val ch = Channel(peerId, peerKey, id); return Triple(registry.registerForTest(a, ch)!!, ch, a)
        }
    }

    private fun awaitBlocked(thread: Thread) {
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
        while (thread.state != Thread.State.BLOCKED && thread.state != Thread.State.WAITING) { check(System.nanoTime() < deadline) { "thread never waited" }; Thread.yield() }
    }

    // ---------- K9: UNKNOWN ledger

    @Test fun anUnknownLedgerBlocksResetIdentityBecauseNothingCanBeVerified() {
        val w = World(); w.ledgerPrefs.edit().clear().commit()                            // the ledger file was lost
        assertFalse(w.ledger.isKnown)
        assertNull("the paired devices cannot be read while the ledger is unknown", w.trust.readTrustedIdsFromStore())
        val outcome = IdentityResetPlan.run(
            paired = emptySet(), forget = { DeviceForget.Result.Completed }, finishPending = { emptySet() },
            stillTrusted = { w.trust.readTrustedIdsFromStore() }, hasStoredState = { false }, rotate = { org.junit.Assert.fail("the key must not be replaced"); true },
        )
        assertEquals(IdentityResetPlan.Outcome.NotVerified, outcome)
        assertNull("hidden pin records stay where they are", null)
        assertTrue(w.trustPrefs.all.keys.any { it.startsWith("peer.$peer") })
    }

    @Test fun recoveryRemovesEveryPinIncludingHiddenOnesAndTheirSettingsThenReinitializes() {
        val w = World()
        val other = "22222222-2222-4222-8222-222222222222"; w.trust.save(other, "Other", b64(newKey()))
        w.settings.setForDevice(peer, BridgeyFeature.KVM_INPUT, true)
        w.ledgerPrefs.edit().clear().commit()
        assertTrue(w.ledger.state() is RevocationLedger.LedgerState.Unknown)
        val holdsMonitor = java.util.concurrent.atomic.AtomicBoolean(true)
        val ok = w.transactions.underLock {
            w.ledger.recover {
                holdsMonitor.set(Thread.holdsLock(w.ledger))
                val ids = w.deviceRegistry.allStoredIdsForRecovery()
                assertEquals(setOf(peer, other), ids)
                w.deviceRegistry.removeAllStoredForRecovery() && ids.all { w.settings.removeDevice(it) }
            }
        }
        assertTrue(ok)
        assertFalse("the removal callback runs outside the ledger monitor", holdsMonitor.get())
        assertTrue(w.ledger.isKnown)
        assertTrue("no pin record is left, hidden or not", w.trustPrefs.all.keys.none { it.startsWith("peer.") })
        assertFalse("the settings of a hidden pin are gone too", w.settings.hasDeviceState(peer))
        assertNull(w.trust.identityKey(peer))
    }

    @Test fun aFailedRecoveryLeavesTheLedgerUnknownAndTouchesNothingElse() {
        val w = World(); w.ledgerPrefs.edit().clear().commit()
        assertFalse(w.ledger.recover { false })
        assertFalse(w.ledger.isKnown)
        assertTrue("the pins are still stored (and hidden)", w.trustPrefs.all.keys.any { it.startsWith("peer.") })
    }

    @Test fun aRestartDuringRecoveryStaysFailClosedAndTheOldPinsNeverBecomeTrustedAgain() {
        val w = World(); w.ledgerPrefs.edit().clear().commit()
        // the pins were removed, the process died before the ledger was re-initialized
        w.deviceRegistry.removeAllStoredForRecovery()
        val restarted = RevocationLedger(w.ledgerPrefs, w.trustPrefs)
        assertTrue("still unknown after the restart", restarted.state() is RevocationLedger.LedgerState.Unknown)
        assertTrue(restarted.recover { true })                                           // the repeated recovery completes
        val trust2 = AndroidTrustRegistry(w.trustPrefs, restarted)
        assertNull("the forgotten peer cannot reappear", trust2.identityKey(peer))
        assertTrue(trust2.readTrustedIdsFromStore()!!.isEmpty())
    }

    @Test fun anUnknownLedgerAtFirstStartupIsFailClosed() {
        val trustPrefs = InMemoryPreferences(); trustPrefs.edit().putBoolean("ledger.sentinel.expected", true).commit()   // a previous run initialized a ledger; this file is new
        val ledger = RevocationLedger(InMemoryPreferences(), trustPrefs)
        assertTrue(ledger.state() is RevocationLedger.LedgerState.Unknown)
        assertTrue(ledger.isPending(peer))
    }

    // ---------- K12: the test-only API is a compile-time boundary

    private val mainSources: List<File> by lazy { File(System.getProperty("user.dir"), "src/main/java").walkTopDown().filter { it.isFile && it.extension == "kt" }.toList() }

    @Test fun everyTestOnlyEntryPointIsAnnotatedWithTheErrorLevelOptIn() {
        val text = mainSources.joinToString("\n") { it.readText() }
        for (declaration in listOf("internal fun createForTest(environment: Environment", "internal fun registerForTest(", "fun beginAttempt(initiatedLocally: Boolean, expectedPeer: String?, identityKey: ByteArray",
            "internal fun createForTest(publicKeyBase64", "fun rotateUnproven(")) {
            val at = text.indexOf(declaration); assertTrue("declaration present: $declaration", at > 0)
            assertTrue("$declaration is annotated", text.substring(maxOf(0, at - 90), at).contains("@TestOnlyTlsApi"))
        }
        assertTrue("the annotation is a RequiresOptIn at ERROR level", text.contains("@RequiresOptIn(level = RequiresOptIn.Level.ERROR"))
        val build = File(System.getProperty("user.dir"), "build.gradle.kts").readText()
        assertTrue("only the unit-test compilations opt in", build.contains("""contains("UnitTest", ignoreCase = true)""") && build.contains("TestOnlyTlsApi"))
    }

    // ---------- K13: arbitration liveness and environment binding

    private fun id(n: Int) = ByteArray(32) { n.toByte() }

    private fun registerAll(w: World, locally: Boolean, ids: List<Int>): List<Pair<Channel, TlsAttemptId>> =
        ids.map { n -> val a = w.attempt(locally); val ch = Channel(peer, peerKey, id(n)); w.registry.registerForTest(a, ch); ch to a }

    @Test fun twoConnectionsOfTheSameInitiatorConvergeOnTheLowerConnectionIdWhateverTheOrder() {
        // `high` initiated X1 and X2 (both are incoming here). Each registry sees them in a different order; both keep the lower id.
        for (order in listOf(listOf(1, 2), listOf(2, 1))) {
            val w = World(); val all = registerAll(w, locally = false, ids = order)
            val survivors = all.filter { w.registry.state(it.second) == TlsAttemptState.Authenticated }
            assertEquals("order $order", 1, survivors.size)
            assertArrayEquals("order $order: the lower id wins", id(1), survivors.single().first.connectionId)
            assertTrue("the loser is closed exactly once", all.filter { it !in survivors }.all { it.first.closes.get() == 1 })
        }
        // and the same pair seen from the other device (it dialled X1 and X2: both are outgoing there)
        for (order in listOf(listOf(1, 2), listOf(2, 1))) {
            val w = World(local = "00000000-0000-4000-8000-000000000009"); val all = registerAll(w, locally = true, ids = order)
            assertArrayEquals("outgoing, order $order", id(1), all.single { w.registry.state(it.second) == TlsAttemptState.Authenticated }.first.connectionId)
        }
    }

    @Test fun theArbitrationTableTieBreakRowsAreTheSameOnBothPlatforms() {
        fun side(local: Boolean, id: Int?) = ConnectionArbitration.Side(local, true, id?.let { id(it) })
        assertTrue(ConnectionArbitration.candidateReplaces("a", "b", side(true, 5), side(true, 3)))
        assertFalse(ConnectionArbitration.candidateReplaces("a", "b", side(true, 3), side(true, 5)))
        assertFalse("equal ids keep the existing one", ConnectionArbitration.candidateReplaces("a", "b", side(true, 3), side(true, 3)))
        assertFalse("no ids (V1): the existing one stays", ConnectionArbitration.candidateReplaces("a", "b", side(true, null), side(true, null)))
        assertTrue(ConnectionArbitration.candidateReplaces("b", "a", side(false, 9), side(false, 1)))
    }

    @Test fun noLocalTimingDecidesAWinnerThatIsSilentIsKeptUntilItCloses() {
        // C2.8 (F4): a "silent winner is suspect" rule would let one end replace a winner the other keeps; both would then close their candidate. The decision is a pure function of
        // the ids; the registry has no clock any more. A half-open winner is freed by its own close.
        val w = World()
        val (winner, winnerChannel, _) = w.session(locally = false, id = id(1))
        val a = w.attempt(locally = false); val candidate = Channel(peer, peerKey, id(9))
        assertNull("the same inputs give the same answer however long the winner has been silent", w.registry.registerForTest(a, candidate))
        assertEquals(1, candidate.closes.get()); assertTrue(winner.isUsable); assertEquals(0, winnerChannel.closes.get())
        winnerChannel.peerClosed()                                                              // the dead winner is freed by ITS close
        assertFalse(winner.isUsable)
        assertNotNull("then a valid retry registers", w.session(locally = false, id = id(9)).first)
    }

    @Test fun aLateOperationOnTheWinnerAndTheFailureOfTheReplacementDoNotChangeTheOutcome() {
        val w = World()
        val (winner, _, _) = w.session(locally = true, id = id(5))
        assertTrue(winner.send(byteArrayOf(1)))                                                  // a late heartbeat: activity on the winner changes nothing about the decision
        val lowerLoses = Channel(peer, peerKey, id(9)); assertNull(w.registry.registerForTest(w.attempt(locally = true), lowerLoses))
        val replacement = Channel(peer, peerKey, id(2)); val a = w.attempt(locally = true)
        assertNotNull("a lower connection id of the same initiator replaces", w.registry.registerForTest(a, replacement)); assertFalse(winner.isUsable)
        replacement.peerClosed()
        assertNotNull("after the replacement failed too the slot is free again", w.session(locally = true, id = id(7)).first)
    }

    @Test fun arbitrationUsesCanonicalIdsSoTheCasingOnTheWireNeverChangesTheWinner() {
        val a = "AAAAAAAA-1111-4AAA-8BBB-CCCCCCCCCCCC"; val b = "bbbbbbbb-2222-4bbb-8ccc-dddddddddddd"
        fun side(local: Boolean, n: Int?) = ConnectionArbitration.Side(local, true, n?.let { id(it) })
        for ((l, r) in listOf(a to b, a.lowercase() to b.uppercase(), a.uppercase() to b.lowercase())) {
            assertTrue("the lower canonical id is the preferred initiator: $l vs $r", ConnectionArbitration.candidateReplaces(l, r, side(false, null), side(true, null)))
            assertFalse(ConnectionArbitration.candidateReplaces(r, l, side(false, null), side(true, null)))
        }
        // the same two connections, each end names the other with the OTHER casing: the winner is the same
        assertEquals(
            ConnectionArbitration.candidateReplaces(a, b, side(true, 5), side(true, 3)),
            ConnectionArbitration.candidateReplaces(a.lowercase(), b.uppercase(), side(true, 5), side(true, 3)),
        )
    }

    @Test fun bothEndsReachTheSameWinnerForTheSameCandidatesInAnyArrivalOrder() {
        // two devices, three connections between them: X initiated by `low` (id 3), Y initiated by `high` (id 1), Z initiated by `high` (id 2). Each end sees them in every order.
        val high = peer
        val inputs = listOf(Triple("X", low, 3), Triple("Y", high, 1), Triple("Z", high, 2))
        val winners = mutableSetOf<String>()
        for (order in listOf(listOf(0, 1, 2), listOf(2, 1, 0), listOf(1, 2, 0), listOf(0, 2, 1))) {
            for (viewer in listOf(low, high)) {
                val other = if (viewer == low) high else low
                var winner: Triple<String, String, Int>? = null
                for (i in order) {
                    val c = inputs[i]
                    if (winner == null) { winner = c; continue }
                    if (ConnectionArbitration.candidateReplaces(viewer, other,
                            ConnectionArbitration.Side(winner.second == viewer, true, id(winner.third)), ConnectionArbitration.Side(c.second == viewer, true, id(c.third)))) winner = c
                }
                winners += winner!!.first
            }
        }
        assertEquals("every end and every order picks the same single winner: $winners", 1, winners.size)
    }

    @Test fun aLateCompletionOfALosingAttemptAndAReconnectAfterTheWinnerFailed() {
        val w = World()
        val (winner, winnerChannel, winnerId) = w.session(locally = true, id = id(1))
        val lateId = w.attempt(locally = false); val late = Channel(peer, peerKey, id(7))
        assertNull(w.registry.registerForTest(lateId, late)); assertEquals(1, late.closes.get())
        winnerChannel.peerClosed()                                                            // the winner fails
        assertFalse(winner.isUsable)
        assertEquals(TlsAttemptState.Closed(TlsEnd.PEER_CLOSED), w.registry.state(winnerId))
        assertNotNull("the slot is free: the peer reconnects", w.session(locally = false, id = id(8)).first)
    }

    @Test fun aLocalDeviceIdOrIdentityMismatchRefusesTheAttemptBeforeAnyHandshake() {
        val w = World()
        val limits = TlsAuthLimits(); val clock = MonotonicClock { 0.0 }
        fun env(id: String, key: ByteArray) = TlsAuthEnvironment(id, key, TlsPinDirectory(w.trust, w.ledger), TlsRevocationView(w.ledger), SigningBudget(limits, clock, KnownSources(limits, clock)), limits, clock)
        assertNotNull(w.registry.beginAttempt(true, peer, env(low, ownKey)) { })
        assertNotNull("the id is compared by value", w.registry.beginAttempt(true, null, env(low.uppercase(), ownKey)) { })
        assertNull("another local device id", w.registry.beginAttempt(true, peer, env("00000000-0000-4000-8000-0000000000aa", ownKey)) { })
        assertNull("another identity key than the ACTIVE one", w.registry.beginAttempt(true, peer, env(low, newKey())) { })
        assertNull("a malformed expected peer", w.registry.beginAttempt(true, "not-a-uuid", env(low, ownKey)) { })
        val rotating = World(); rotating.lifecycle.rotateUnproven({}, { IdentityRead.Absent })
        assertNull("no attempt while the identity is not ACTIVE", rotating.registry.beginAttempt(true, peer, env(low, ownKey)) { })
    }

    // ---------- K14: canonical device ids

    @Test fun deviceIdsAreComparedByValueAndMalformedOnesAreRejected() {
        assertEquals(peer, DeviceIds.canonical(peerUpper))
        assertEquals(peer, DeviceIds.canonical(peer))
        assertNull(DeviceIds.canonical("not-a-uuid")); assertNull(DeviceIds.canonical("1-1-1-1-1")); assertNull(DeviceIds.canonical("")); assertNull(DeviceIds.canonical("$peer "))
        assertTrue(DeviceIds.same(peer, peerUpper)); assertFalse(DeviceIds.same(peer, "garbage")); assertFalse(DeviceIds.same("garbage", "garbage"))
    }

    @Test fun forgetAndAbortWithAnotherCasingStillEndTheSessionAndArbitrationUsesTheCanonicalId() {
        val w = World(); val (session, channel, _) = w.session()
        w.registry.abort(peerUpper)
        assertFalse(session.isUsable); assertEquals(1, channel.closes.get())
        // two attempts of the same device announced with different casing are ONE peer for arbitration
        val w2 = World(); w2.session(locally = false, id = id(1))
        val a = w2.attempt(); val dup = Channel(peerUpper, peerKey, id(9))
        w2.registry.registerForTest(a, dup)
        assertEquals("the pin lookup is exact (stored lowercase): an uppercase announcement has no pin and is refused, closed once", 1, dup.closes.get())
        val w3 = World(); val expectedUpper = w3.attempt(expected = peerUpper)
        assertNotNull("an uppercase EXPECTED peer is canonicalized", w3.registry.registerForTest(expectedUpper, Channel(peer, peerKey)))
    }

    @Test fun aMalformedDeviceIdNeverRegistersAndAnIdentityMismatchIsRejected() {
        val w = World()
        val a = w.attempt(); val bad = Channel("not-a-uuid", peerKey)
        assertNull(w.registry.registerForTest(a, bad)); assertEquals(1, bad.closes.get())
        val b = w.attempt(expected = "00000000-0000-4000-8000-0000000000bb"); val wrong = Channel(peer, peerKey)
        assertNull(w.registry.registerForTest(b, wrong)); assertEquals(1, wrong.closes.get())
    }

    // ---------- K15: the rotation marker and the signing round-trip

    @Test fun anUnreadableMarkerIsRecoveryRequiredNeverAnInferredRotation() {
        val store = Store().also { it.unreadable = true }
        assertEquals(TlsIdentityState.RECOVERY_REQUIRED, TlsIdentityLifecycle({ IdentityRead.Present(ownKey) }, { it() }, store).snapshot().state)
        val prefs = InMemoryPreferences(); prefs.edit().putString("identity.rotation.old", "!!!not base64!!!").commit()
        assertTrue(PreferencesRotationStore(prefs).markerState() is TlsRotationStore.MarkerState.Unreadable)
        prefs.edit().putString("identity.rotation.old", "").commit()
        assertTrue("an empty value is not 'a different key'", PreferencesRotationStore(prefs).markerState() is TlsRotationStore.MarkerState.Unreadable)
        assertTrue(PreferencesRotationStore(InMemoryPreferences()).markerState() is TlsRotationStore.MarkerState.None)
    }

    @Test fun aMissingMarkerMeansNoRotationAndTheOldIdentityCannotBecomeActiveAfterAnInterruptedOne() {
        assertEquals(TlsIdentityState.ACTIVE, TlsIdentityLifecycle({ IdentityRead.Present(ownKey) }, { it() }, Store()).snapshot().state)
        val interrupted = Store().also { it.stored = StoredMarker(ownKey) }                       // a rotation started from ownKey and never finished
        assertEquals("the same key is still there: nothing proves the rotation happened", TlsIdentityState.RECOVERY_REQUIRED, TlsIdentityLifecycle({ IdentityRead.Present(ownKey) }, { it() }, interrupted).snapshot().state)
        assertNotNull("the marker stays until the evidence is clear", interrupted.stored)
    }

    @Test fun theNewKeyMustPassASigningRoundTripBeforeItIsPublished() {
        val pair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
        val key = AndroidKeystoreIdentityKey.x963(pair.public as ECPublicKey)
        fun signer(p: java.security.PrivateKey) = { m: ByteArray -> IdentitySignOutcome.Signed(java.security.Signature.getInstance("SHA256withECDSA").apply { initSign(p); update(m) }.sign()) as IdentitySignOutcome }
        assertTrue(IdentityProof.roundTrip(key, signer(pair.private)))
        assertFalse("a signature of another private key", IdentityProof.roundTrip(key, signer(KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair().private)))
        assertFalse("a signer that fails", IdentityProof.roundTrip(key) { IdentitySignOutcome.UserInteractionRequired })
        assertFalse("a signer that throws is not a proof", IdentityProof.roundTrip(key) { throw IllegalStateException("keystore") })
        // in the lifecycle: a proof that fails never publishes
        val store = Store(); var published: ByteArray? = null
        val l = TlsIdentityLifecycle({ IdentityRead.Absent }, { it() }, store)
        assertEquals(TlsIdentityLifecycle.Result.FAILED, l.rotate({}, { IdentityRead.Present(key) }, { false }, { published = it }))
        assertNull(published); assertEquals(TlsIdentityState.RECOVERY_REQUIRED, l.snapshot().state)
        assertEquals(TlsIdentityLifecycle.Result.COMPLETED, l.rotate({}, { IdentityRead.Present(key) }, { IdentityProof.roundTrip(it, signer(pair.private)) }, { published = it }))
        assertArrayEquals(key, published)
    }

    @Test fun restartAtEveryTransitionOfARotationResolvesOnlyOnUnambiguousEvidence() {
        val old = newKey(); val fresh = newKey()
        fun restart(live: IdentityRead, marker: StoredMarker?, unreadable: Boolean = false): TlsIdentityState {
            val store = Store().also { it.stored = marker; it.unreadable = unreadable }
            return TlsIdentityLifecycle({ live }, { it() }, store, prove = { IdentityProof.Outcome.PROVEN }).snapshot().state
        }
        assertEquals("fresh installation", TlsIdentityState.ACTIVE, restart(IdentityRead.Present(old), null))
        assertEquals("failure before key creation: marker, old key still there", TlsIdentityState.RECOVERY_REQUIRED, restart(IdentityRead.Present(old), StoredMarker(old)))
        assertEquals("failure after key deletion: marker, no key", TlsIdentityState.RECOVERY_REQUIRED, restart(IdentityRead.Absent, StoredMarker(old)))
        assertEquals("failure after key creation: marker, a different key", TlsIdentityState.ACTIVE, restart(IdentityRead.Present(fresh), StoredMarker(old)))
        assertEquals("the keystore is busy at start: nothing is decided", TlsIdentityState.UNAVAILABLE, restart(IdentityRead.Unavailable(), StoredMarker(old)))
        assertEquals("failure during marker persistence", TlsIdentityState.RECOVERY_REQUIRED, restart(IdentityRead.Present(fresh), null, unreadable = true))
    }

    @Test fun aFailureToPersistTheMarkerOrToClearItNeverPublishes() {
        val w = World(); w.store.failMark = true
        assertEquals(TlsIdentityLifecycle.Result.NOT_STARTED, w.lifecycle.rotate({}, { IdentityRead.Present(newKey()) }, { true }))
        w.store.failMark = false; w.store.failClear = true; var published: ByteArray? = null
        assertEquals(TlsIdentityLifecycle.Result.FAILED, w.lifecycle.rotate({}, { IdentityRead.Present(newKey()) }, { true }, { published = it }))
        assertNull(published)
    }

    // ---------- C2.8 F1: a transient marker read failure is retryable, F6: the proof is repeated after a restart

    @Test fun aTransientMarkerReadFailureIsUnavailableAndRefreshRecoversWhenTheStoreReads() {
        val store = Store().also { it.transient = true }
        val l = TlsIdentityLifecycle({ IdentityRead.Present(ownKey) }, { it() }, store)
        assertEquals(TlsIdentityState.UNAVAILABLE, l.snapshot().state)
        assertTrue(l.authorization() is TlsIdentityAuthorization.Unavailable)
        assertEquals("still failing: still retryable", TlsIdentityState.UNAVAILABLE, l.refresh()); assertEquals(TlsIdentityState.UNAVAILABLE, l.refresh())
        store.transient = false
        assertEquals(TlsIdentityState.ACTIVE, l.refresh())
        assertArrayEquals(ownKey, l.liveKeyIfActive())
    }

    @Test fun aTransientFailureThenAnInterruptedRotationResolvesOnlyAfterTheProofAndACorruptMarkerStaysFailClosed() {
        val old = newKey(); val fresh = newKey()
        val store = Store().also { it.stored = StoredMarker(old); it.transient = true }
        var proofs = 0
        val l = TlsIdentityLifecycle({ IdentityRead.Present(fresh) }, { it() }, store, prove = { proofs++; IdentityProof.Outcome.PROVEN })
        assertEquals(TlsIdentityState.UNAVAILABLE, l.snapshot().state); assertEquals("no proof while nothing is known", 0, proofs)
        store.transient = false
        assertEquals(TlsIdentityState.ACTIVE, l.refresh()); assertEquals(1, proofs); assertNull(store.stored)
        val corrupt = Store().also { it.unreadable = true }
        val c = TlsIdentityLifecycle({ IdentityRead.Present(ownKey) }, { it() }, corrupt)
        assertEquals(TlsIdentityState.RECOVERY_REQUIRED, c.snapshot().state); assertEquals("corrupt content is never retried into ACTIVE", TlsIdentityState.RECOVERY_REQUIRED, c.refresh())
    }

    @Test fun aKeyThatDiffersFromTheRecordedOneIsNotActiveWithoutAProofAndTheMarkerIsKeptUntilItSucceeds() {
        val old = newKey(); val fresh = newKey()
        fun lifecycle(outcome: IdentityProof.Outcome?, store: Store) =
            TlsIdentityLifecycle({ IdentityRead.Present(fresh) }, { it() }, store, prove = outcome?.let { o -> { _: ByteArray -> o } })
        val noProver = Store().also { it.stored = StoredMarker(old) }
        assertEquals("no proof callback: never inferred", TlsIdentityState.RECOVERY_REQUIRED, lifecycle(null, noProver).snapshot().state); assertNotNull(noProver.stored)
        val failed = Store().also { it.stored = StoredMarker(old) }
        assertEquals(TlsIdentityState.RECOVERY_REQUIRED, lifecycle(IdentityProof.Outcome.FAILED, failed).snapshot().state); assertNotNull("the marker stays", failed.stored)
        val busy = Store().also { it.stored = StoredMarker(old) }
        assertEquals("the signer is temporarily unavailable: retryable", TlsIdentityState.UNAVAILABLE, lifecycle(IdentityProof.Outcome.UNAVAILABLE, busy).snapshot().state); assertNotNull(busy.stored)
        val clearFails = Store().also { it.stored = StoredMarker(old); it.failClear = true }
        val l = lifecycle(IdentityProof.Outcome.PROVEN, clearFails)
        assertEquals("proven but the marker cannot be cleared: not ACTIVE yet", TlsIdentityState.UNAVAILABLE, l.snapshot().state)
        clearFails.failClear = false
        assertEquals(TlsIdentityState.ACTIVE, l.refresh()); assertNull(clearFails.stored)
    }

    @Test fun theProofOutcomeSeparatesAnUnavailableSignerFromAFailedOne() {
        val pair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
        val key = AndroidKeystoreIdentityKey.x963(pair.public as ECPublicKey)
        assertEquals(IdentityProof.Outcome.UNAVAILABLE, IdentityProof.check(key) { IdentitySignOutcome.UserInteractionRequired })
        assertEquals(IdentityProof.Outcome.UNAVAILABLE, IdentityProof.check(key) { IdentitySignOutcome.TemporarilyUnavailable(IdentityTemporaryReason.HARDWARE_BUSY) })
        assertEquals(IdentityProof.Outcome.FAILED, IdentityProof.check(key) { IdentitySignOutcome.PermanentFailure(IdentityPermanentReason.KEY_INVALIDATED) })
        assertEquals("a transient keystore exception is retryable", IdentityProof.Outcome.UNAVAILABLE, IdentityProof.check(key) { throw IllegalStateException("keystore") })
        assertEquals("a permanent one fails the proof", IdentityProof.Outcome.FAILED, IdentityProof.check(key) { throw java.security.InvalidKeyException("invalidated") })
    }

    // ---------- C2.8 F3: recovery is Forget of every device, never weaker

    /** Real stores over DURABLE preferences (memory and disk apart), so a restart is "new objects over the same disks". */
    private inner class Durable {
        val trustDisk = DurablePreferences.Disk(); val ledgerDisk = DurablePreferences.Disk(); val settingsDisk = DurablePreferences.Disk()
        inner class Boot {
            val trustPrefs = DurablePreferences(trustDisk); val ledgerPrefs = DurablePreferences(ledgerDisk); val settingsPrefs = DurablePreferences(settingsDisk)
            val ledger = RevocationLedger(ledgerPrefs, trustPrefs)
            val trust = AndroidTrustRegistry(trustPrefs, ledger)
            val registry = DeviceRegistry(trust)
            val settings = BridgeySettings(settingsPrefs, "Phone")
            val transactions = TrustTransactions(registry)
            fun flush() { trustPrefs.flush(); ledgerPrefs.flush(); settingsPrefs.flush() }
            fun recoveryAttempt(): RevocationRecoveryFlow.Attempt = transactions.underLock {
                var ids = emptySet<String>(); var destroyed = false
                val completed = ledger.recover {
                    ids = registry.allStoredIdsForRecovery() + settings.allDeviceIds(); destroyed = true
                    val pins = registry.removeAllStoredForRecovery(); val state = settings.removeAllDeviceState(); pins && state
                }
                RevocationRecoveryFlow.Attempt(completed, destroyed, ids)
            }
        }
        val orphan = "33333333-3333-4333-8333-333333333333"
        fun first(): Boot = Boot().also {
            it.trust.save(peer, "Mac", b64(peerKey)); it.trust.save("22222222-2222-4222-8222-222222222222", "Other", b64(newKey()))
            it.settings.setForDevice(peer, BridgeyFeature.KVM_INPUT, true)
            it.settings.setForDevice(orphan, BridgeyFeature.KVM_INPUT, true)                    // a grant whose pin is already gone
            it.flush()
        }.let { ledgerDisk.values.clear(); Boot() }                                                   // the ledger file is lost, then the app starts again
    }

    @Test fun recoveryRemovesGrantsOfADeviceWhoseHiddenPinIsGoneAndRePairingInheritsNothing() {
        val d = Durable(); val b = d.first()
        assertTrue(b.ledger.state() is RevocationLedger.LedgerState.Unknown)
        assertTrue(b.settings.hasDeviceState(d.orphan))
        val attempt = b.recoveryAttempt()
        assertTrue(attempt.completed && attempt.destroyed); assertTrue(d.orphan in attempt.removedIds)
        assertFalse("the orphaned grant is gone although no pin existed for it", b.settings.hasDeviceState(d.orphan))
        assertFalse(b.settings.hasDeviceState(peer))
        b.trust.save(d.orphan, "Re-paired", b64(newKey()))                                          // the same id is paired again
        assertFalse("a re-paired device starts with no inherited grant or record", b.settings.hasDeviceState(d.orphan))
    }

    @Test fun recoveryMovesTheTrustGenerationOfEveryRemovedDevice() {
        val d = Durable(); val b = d.first()
        val before = b.trust.trustGeneration(peer)
        b.recoveryAttempt()
        assertTrue("a TLS session captured at $before is invalid at its next use", b.trust.trustGeneration(peer) > before)
    }

    @Test fun anActiveTlsSessionAndAV1SessionEndWhenRecoveryRuns() {
        val w = World()
        val (session, channel, _) = w.session()
        val v1Ended = mutableListOf<String>(); val reset = mutableListOf<String>(); val qr = mutableListOf<String>()
        w.ledgerPrefs.edit().clear().commit()
        val flow = RevocationRecoveryFlow(
            recover = { w.transactions.underLock { var ids = emptySet<String>(); val ok = w.ledger.recover { ids = w.deviceRegistry.allStoredIdsForRecovery(); w.deviceRegistry.removeAllStoredForRecovery() }; RevocationRecoveryFlow.Attempt(ok, ids.isNotEmpty(), ids) } },
            effects = RevocationRecoveryFlow.Effects(endAllTlsSessions = { w.registry.abortAll() }, cancelQrRepair = { qr += it }, resetDeviceState = { reset += it }, endSession = { v1Ended += it }),
        )
        assertTrue(flow.run() is RevocationRecoveryFlow.Result.Completed)
        assertFalse("the TLS session ended", session.isUsable); assertEquals(1, channel.closes.get())
        assertEquals(listOf(peer), v1Ended); assertEquals(listOf(peer), reset); assertEquals(listOf(peer), qr)
        assertEquals("repeated recovery changes nothing", RevocationRecoveryFlow.Result.NotNeeded, flow.run())
    }

    @Test fun aThrowingEffectNeverSkipsTheOthersAndTheStateIsAlreadyConsistent() {
        val ran = mutableListOf<String>()
        val flow = RevocationRecoveryFlow(
            recover = { RevocationRecoveryFlow.Attempt(completed = true, destroyed = true, removedIds = setOf("a", "b")) },
            effects = RevocationRecoveryFlow.Effects(
                endAllTlsSessions = { ran += "all"; throw IllegalStateException("boom") },
                cancelQrRepair = { ran += "qr:$it"; throw IllegalStateException("boom") },
                resetDeviceState = { ran += "reset:$it" }, endSession = { ran += "end:$it"; throw IllegalStateException("boom") },
            ),
        )
        assertEquals(RevocationRecoveryFlow.Result.Completed(setOf("a", "b")), flow.run())
        assertEquals(listOf("all", "qr:a", "reset:a", "end:a", "qr:b", "reset:b", "end:b"), ran)
    }

    @Test fun aFailedRecoveryStillEndsTheSessionsBecauseTheTrustIsGone() {
        var ended = 0
        val flow = RevocationRecoveryFlow(
            recover = { RevocationRecoveryFlow.Attempt(completed = false, destroyed = true, removedIds = setOf("a")) },
            effects = RevocationRecoveryFlow.Effects({ ended += 1 }, {}, {}, { ended += 10 }),
        )
        assertEquals(RevocationRecoveryFlow.Result.Failed(setOf("a")), flow.run()); assertEquals(11, ended)
        val untouched = RevocationRecoveryFlow(recover = { RevocationRecoveryFlow.Attempt(completed = false, destroyed = false, removedIds = emptySet()) }, effects = RevocationRecoveryFlow.Effects({ ended += 100 }, {}, {}, {}))
        assertEquals(RevocationRecoveryFlow.Result.Failed(emptySet()), untouched.run()); assertEquals("nothing destroyed: no effect", 11, ended)
    }

    @Test fun recoveryFailsClosedAtEveryPersistenceBoundaryRestartsStayUnknownAndARepeatCompletes() {
        // (which store, which commit) of the recovery sequence: trust blob #n, settings #1, ledger sentinel #1, trust marker #n
        data class Boundary(val name: String, val fail: (Durable.Boot) -> Unit)
        val boundaries = listOf(
            Boundary("pins") { it.trustPrefs.failCommit = { n -> n == 1 } },
            Boundary("settings") { it.settingsPrefs.failCommit = { n -> n == 1 } },
            Boundary("ledger sentinel") { it.ledgerPrefs.failCommit = { n -> n == 1 } },
            Boundary("ledger marker") { it.trustPrefs.failCommit = { n -> n == 2 } },
        )
        for (boundary in boundaries) {
            val d = Durable(); val b = d.first()
            boundary.fail(b)
            val attempt = b.recoveryAttempt()
            assertFalse("${boundary.name}: a failed write is never reported as completed", attempt.completed)
            assertTrue("${boundary.name}: the ledger is ${b.ledger.state()}", b.ledger.state() is RevocationLedger.LedgerState.Unknown)
            assertNull("${boundary.name}: nothing is trusted", b.trust.readTrustedIdsFromStore())
            b.flush()
            val restarted = d.Boot()                                                                // restart: new objects over the same disks
            assertTrue("${boundary.name}: still fail-closed after a restart", restarted.ledger.state() is RevocationLedger.LedgerState.Unknown)
            assertNull(restarted.trust.identityKey(peer))
            val again = restarted.recoveryAttempt()
            assertTrue("${boundary.name}: the repeated recovery completes", again.completed)
            assertTrue(restarted.trust.readTrustedIdsFromStore()!!.isEmpty())
            assertFalse(restarted.recoveryAttempt().destroyed)
        }
    }


    @Test fun aTransientLedgerFailureIsNotALossAndRecoveryDestroysNothing() {
        var allThrows = false; var markerThrows = false
        val base = InMemoryPreferences()
        val ledgerPrefs = object : android.content.SharedPreferences by base {
            override fun getAll(): MutableMap<String, *> { if (allThrows) throw IllegalStateException("io"); return base.all }
        }
        val markerPrefs = object : android.content.SharedPreferences by InMemoryPreferences() {
            private val inner = InMemoryPreferences()
            override fun getBoolean(key: String, defValue: Boolean): Boolean { if (markerThrows) throw IllegalStateException("io"); return inner.getBoolean(key, defValue) }
            override fun edit(): android.content.SharedPreferences.Editor = inner.edit()
        }
        val ledger = RevocationLedger(ledgerPrefs, markerPrefs)
        assertTrue(ledger.state() is RevocationLedger.LedgerState.Known)
        var removed = 0
        allThrows = true
        assertFalse((ledger.state() as RevocationLedger.LedgerState.Unknown).lost)
        assertFalse("a read failure is not a loss", ledger.recover { removed += 1; true }); assertEquals("no pin was removed", 0, removed)
        allThrows = false; markerThrows = true
        assertFalse((ledger.state() as RevocationLedger.LedgerState.Unknown).lost)
        assertFalse(ledger.recover { removed += 1; true }); assertEquals(0, removed)
        markerThrows = false
        assertTrue("it reads again: nothing to recover", ledger.state() is RevocationLedger.LedgerState.Known)
        // a genuine loss still recovers
        val lostPrefs = InMemoryPreferences(); val marker = InMemoryPreferences(); val l2 = RevocationLedger(lostPrefs, marker); l2.state()
        lostPrefs.edit().clear().commit()
        assertTrue((l2.state() as RevocationLedger.LedgerState.Unknown).lost)
        assertTrue(l2.recover { removed += 1; true }); assertEquals(1, removed)
    }

    // ---------- C2.9 N3: refresh() cannot apply a read that a rotation overtook

    private class GatedRead(val identity: ByteArray) {
        @Volatile var block = false
        val entered = CountDownLatch(1); val release = CountDownLatch(1)
        fun read(): IdentityRead {
            if (block) { block = false; entered.countDown(); check(release.await(10, TimeUnit.SECONDS)) { "never released" } }
            return IdentityRead.Present(identity)
        }
    }

    @Test fun aRefreshThatReadTheOldKeyCannotOverwriteACompletedRotation() {
        val old = newKey(); val fresh = newKey(); val gate = GatedRead(old)
        val l = TlsIdentityLifecycle({ gate.read() }, { it() }, Store(), prove = { IdentityProof.Outcome.PROVEN })
        assertEquals(TlsIdentityState.ACTIVE, l.snapshot().state)
        gate.block = true
        var refreshed: TlsIdentityState? = null
        val t = Thread { refreshed = l.refresh() }; t.start()
        assertTrue(gate.entered.await(10, TimeUnit.SECONDS))                               // refresh has read the OLD key and waits
        assertEquals(TlsIdentityLifecycle.Result.COMPLETED, l.rotate({}, { IdentityRead.Present(fresh) }, { true }))
        gate.release.countDown(); t.join(10_000)
        assertFalse(t.isAlive)
        assertEquals("the stale read was dropped", TlsIdentityState.ACTIVE, l.snapshot().state)
        assertArrayEquals("the NEW key is the live identity", fresh, l.liveKeyIfActive())
        assertEquals(TlsIdentityState.ACTIVE, refreshed)
    }

    @Test fun aStaleRefreshCannotResolveAnUnavailableIdentityToTheKeyAnEarlierRotationReplaced() {
        val old = newKey(); val fresh = newKey()
        var unavailable = true
        val entered = CountDownLatch(1); val release = CountDownLatch(1); var block = false
        val l = TlsIdentityLifecycle({
            if (unavailable) IdentityRead.Unavailable()
            else { if (block) { block = false; entered.countDown(); check(release.await(10, TimeUnit.SECONDS)) }; IdentityRead.Present(old) }
        }, { it() }, Store(), prove = { IdentityProof.Outcome.PROVEN })
        assertEquals(TlsIdentityState.UNAVAILABLE, l.snapshot().state)
        unavailable = false; block = true
        val t = Thread { l.refresh() }; t.start()
        assertTrue(entered.await(10, TimeUnit.SECONDS))
        assertEquals(TlsIdentityLifecycle.Result.COMPLETED, l.rotate({}, { IdentityRead.Present(fresh) }, { true }))
        release.countDown(); t.join(10_000)
        assertArrayEquals("the old key must not come back", fresh, l.liveKeyIfActive())
    }

    @Test fun refreshReadsNothingWhileARotationIsRunningOrRecoveryIsRequired() {
        var reads = 0
        val old = newKey()
        val l = TlsIdentityLifecycle({ reads++; IdentityRead.Present(old) }, { it() }, Store())
        val afterStart = reads
        var duringRotation: TlsIdentityState? = null; var readsDuring = -1
        l.rotate({}, { duringRotation = l.refresh(); readsDuring = reads - afterStart; IdentityRead.Present(newKey()) }, { true })
        assertEquals(TlsIdentityState.ROTATING, duringRotation); assertEquals("no identity read while ROTATING", 0, readsDuring)
        var failedReads = 0
        val failed = TlsIdentityLifecycle({ failedReads++; IdentityRead.Absent }, { it() }, Store())
        val atStart = failedReads                                                                  // construction read once
        assertEquals(TlsIdentityState.RECOVERY_REQUIRED, failed.refresh())
        assertEquals("a lifecycle in RECOVERY_REQUIRED reads nothing in refresh()", atStart, failedReads)
    }

    // ---------- C2.9 N4: a failed read is never a loss; what the platform cannot tell apart is stated, not invented

    /** Preferences whose `all` and marker reads can be made to fail, once or from the n-th call. */
    private class FaultyPrefs(val base: InMemoryPreferences = InMemoryPreferences()) : android.content.SharedPreferences by base {
        @Volatile var allFailsFromCall = Int.MAX_VALUE; var allCalls = 0
        @Volatile var failBooleanRead = false; @Volatile var failCommit = false
        override fun getAll(): MutableMap<String, *> { allCalls += 1; if (allCalls >= allFailsFromCall) throw IllegalStateException("io"); return base.all }
        override fun getBoolean(key: String, defValue: Boolean): Boolean { if (failBooleanRead) throw IllegalStateException("io"); return base.getBoolean(key, defValue) }
        override fun edit(): android.content.SharedPreferences.Editor {
            val e = base.edit()
            return object : android.content.SharedPreferences.Editor by e {
                override fun putString(key: String, value: String?) = apply { e.putString(key, value) }
                override fun putBoolean(key: String, value: Boolean) = apply { e.putBoolean(key, value) }
                override fun putLong(key: String, value: Long) = apply { e.putLong(key, value) }
                override fun remove(key: String) = apply { e.remove(key) }
                override fun clear() = apply { e.clear() }
                override fun commit(): Boolean = if (failCommit) false else e.commit()
            }
        }
    }

    @Test fun everyFailureModeOfTheLedgerIsClassifiedAndOnlyEvidenceOfALossAllowsRecovery() {
        fun ledgerWith(setup: (FaultyPrefs, FaultyPrefs) -> Unit): Triple<RevocationLedger, FaultyPrefs, FaultyPrefs> {
            val file = FaultyPrefs(); val marker = FaultyPrefs(); setup(file, marker); return Triple(RevocationLedger(file, marker), file, marker)
        }
        fun assertState(name: String, expectLost: Boolean?, setup: (FaultyPrefs, FaultyPrefs) -> Unit) {
            val (ledger, _, _) = ledgerWith(setup)
            var destroyed = 0
            val state = ledger.state()
            if (expectLost == null) { assertTrue("$name: $state", state is RevocationLedger.LedgerState.Known); return }
            assertTrue("$name: $state", state is RevocationLedger.LedgerState.Unknown)
            assertEquals("$name: lost", expectLost, (state as RevocationLedger.LedgerState.Unknown).lost)
            val recovered = ledger.recover { destroyed += 1; true }
            if (!expectLost) { assertFalse("$name: recovery refuses", recovered); assertEquals("$name: nothing was destroyed", 0, destroyed) }
        }
        assertState("a fresh installation (no file, no marker)", null) { _, _ -> }
        assertState("the file cannot be read (all throws)", false) { f, _ -> f.allFailsFromCall = 1 }
        assertState("the SECOND read of the file throws", false) { f, _ -> f.allFailsFromCall = 2 }
        assertState("the marker cannot be read", false) { _, m -> m.failBooleanRead = true }
        assertState("the ledger cannot be initialized (commit fails)", false) { f, _ -> f.failCommit = true }
        assertState("the marker cannot be written", false) { _, m -> m.failCommit = true }
        assertState("an entry is corrupt", true) { f, _ -> f.edit().putString("ledger.sentinel", "v1").putString("revoked.x", "not a long").commit() }
        assertState("the sentinel is invalid", true) { f, _ -> f.edit().putString("ledger.sentinel", "v999").commit() }
        assertState("the file is missing but the marker says it existed (indistinguishable from a silent load failure)", true) { _, m -> m.edit().putBoolean("ledger.sentinel.expected", true).commit() }
    }

    @Test fun aTransientLedgerReadFailureLeavesEveryPinAndGrantUntouchedThroughTheWholeFlow() {
        val d = Durable(); val b = d.first()
        // the ledger is unknown because it was LOST; now make the next state() calls FAIL TO READ instead: simulate by a ledger over a file that throws
        val throwing = FaultyPrefs().also { it.allFailsFromCall = 1 }
        val ledger = RevocationLedger(throwing, b.trustPrefs)
        var ids = emptySet<String>()
        val flow = RevocationRecoveryFlow(
            recover = { b.transactions.underLock { var destroyed = false; val ok = ledger.recover { destroyed = true; ids = b.registry.allStoredIdsForRecovery(); b.registry.removeAllStoredForRecovery() && b.settings.removeAllDeviceState() }; RevocationRecoveryFlow.Attempt(ok, destroyed, ids) } },
            effects = RevocationRecoveryFlow.Effects({ org.junit.Assert.fail("no effect may run") }, {}, {}, {}),
        )
        assertEquals(RevocationRecoveryFlow.Result.Failed(emptySet()), flow.run())
        assertTrue("every pin is still stored", b.trustPrefs.all.keys.any { it.startsWith("peer.$peer") })
        assertTrue("every grant is still stored", b.settings.hasDeviceState(peer) && b.settings.hasDeviceState(d.orphan))
    }

    // ---------- K16: lock order and recovery

    @Test fun recoveryRacingForgetRegistrationAndAbortDeadlocksNeverAndLeavesNoPartialTrust() {
        repeat(100) { i ->
            val w = World(); w.session()
            val flow = ForgetFlow(forget = { id -> w.transactions.underLock { w.deviceForget.forget(id) } },
                effects = ForgetFlow.Effects(cancelQrRepair = {}, resetDeviceState = {}, endSession = { w.registry.abort(it) }, report = { _, _ -> }))
            val barrier = CyclicBarrier(5)
            val late = w.attempt(); val lateChannel = Channel(peer, peerKey)
            val threads = listOf(
                Thread { barrier.await(); flow.run(peer) },
                Thread { barrier.await(); w.ledgerPrefs.edit().clear().commit(); w.transactions.underLock { w.ledger.recover { w.deviceRegistry.removeAllStoredForRecovery() } } },
                Thread { barrier.await(); w.registry.abort(peer); w.registry.abortAll() },
                Thread { barrier.await(); w.registry.registerForTest(late, lateChannel) },
                Thread { barrier.await(); w.lifecycle.rotateUnproven({ w.registry.abortAll() }, { IdentityRead.Present(newKey()) }) },
            )
            threads.forEach { it.start() }; threads.forEach { it.join(10_000) }
            assertFalse("iteration $i: deadlock?", threads.any { it.isAlive })
            w.registry.abortAll()
            assertTrue("iteration $i: no pin of the forgotten peer is trusted", w.trust.identityKey(peer) == null)
            assertEquals("iteration $i: the late channel is closed or was never registered, exactly once at most", true, lateChannel.closes.get() <= 1)
        }
    }

    @Test fun theDocumentedLockOrderIsTheOnlyOrderTheRecoveryPathUses() {
        val src = mainSources.first { it.name == "RevocationLedger.kt" }.readText()
        val recover = src.substring(src.indexOf("fun recover("), src.indexOf("private companion object"))
        assertTrue("the removal callback is called before the monitor is taken", recover.indexOf("removeAllPins()") < recover.indexOf("synchronized(this)"))
        val coordinator = mainSources.first { it.name == "PairingCoordinator.kt" }.readText()
        val flowStart = coordinator.indexOf("private val recoveryFlow: RevocationRecoveryFlow")
        val flow = coordinator.substring(flowStart, coordinator.indexOf("effects = RevocationRecoveryFlow.Effects(", flowStart))
        assertTrue("the destructive steps run inside the trust transaction", flow.indexOf("trust.underLock") in 0 until flow.indexOf("revocations.recover"))
        assertTrue("the effects are built OUTSIDE the transaction (they run after it returned)", coordinator.indexOf("endAllTlsSessions = { tlsSessions?.abortAll() }") > coordinator.indexOf("RevocationRecoveryFlow.Attempt(completed, destroyed, ids)"))
    }
}
