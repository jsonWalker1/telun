package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * F-B2: the device's other state, its QR repair and its session are touched only when a Forget took effect.
 * Runs the real [DeviceForget] over the crash-aware preferences fake and spies on the coordinator's effects.
 * The wiring inside PairingCoordinator (the lambdas passed to [ForgetFlow.Effects]) is not covered here.
 */
class ForgetFlowTest {
    private val a = "11111111-1111-4111-8111-111111111111"
    private val b = "22222222-2222-4222-8222-222222222222"
    private val c = "33333333-3333-4333-8333-333333333333"

    private class World {
        val trustPrefs = DurablePreferences(DurablePreferences.Disk())
        val settingsPrefs = DurablePreferences(DurablePreferences.Disk())
        val revokedPrefs = DurablePreferences(DurablePreferences.Disk())
        val ledger = RevocationLedger(revokedPrefs)
        val registry = DeviceRegistry(AndroidTrustRegistry(trustPrefs, ledger))
        val settings = BridgeySettings(settingsPrefs, "Phone")
        val deviceForget = DeviceForget(ledger, registry, settings) { }
        val calls = mutableListOf<String>()
        val reports = mutableListOf<Pair<String, DeviceForget.Result>>()
        val flow = ForgetFlow(
            forget = { id -> deviceForget.forget(id) },
            effects = ForgetFlow.Effects(
                cancelQrRepair = { calls += "cancelQr:$it" },
                resetDeviceState = { calls += "reset:$it" },
                endSession = { calls += "end:$it" },
                report = { id, result -> calls += "report:$id"; reports += id to result },
            ),
        )
    }

    private fun world(vararg ids: String) = World().also { w ->
        ids.forEach { assertTrue(w.registry.remember(it, "Mac", "key-$it")) }
        w.settings.setForDevice(ids.first(), BridgeyFeature.KVM_INPUT, true)
        w.trustPrefs.flush(); w.settingsPrefs.flush()
    }

    @Test
    fun aCompletedForgetResetsTheStateReportsAndThenEndsTheSession() {
        val w = world(a)
        assertEquals(DeviceForget.Result.Completed, w.flow.run(a))
        assertEquals(listOf("cancelQr:$a", "reset:$a", "report:$a", "end:$a"), w.calls)
        assertNull(w.registry.identityKey(a))
    }

    @Test
    fun aForgetThatDidNotStartLeavesTheDeviceItsStateAndItsSessionAndIsOnlyReported() {
        val w = world(a)
        w.revokedPrefs.failCommit = { true } // the revocation cannot be recorded
        assertEquals(DeviceForget.Result.NotStarted, w.flow.run(a))
        assertEquals("no QR cancel, no state reset, no session end", listOf("report:$a"), w.calls)
        assertEquals(DeviceForget.Result.NotStarted, w.reports.single().second)
        assertNotNull("still trusted", w.registry.identityKey(a))
        assertTrue("its grants are intact", w.settingsPrefs.all.keys.any { it.contains(a) })
    }

    @Test
    fun anUnsupportedIdIsOnlyReportedAndTouchesNothing() {
        val w = world(a)
        listOf("X.y", "", "not-a-uuid").forEach { id ->
            assertEquals(DeviceForget.Result.InvalidDeviceId, w.flow.run(id))
        }
        assertTrue("only reports", w.calls.all { it.startsWith("report:") })
        assertEquals(3, w.reports.size)
        assertNotNull(w.registry.identityKey(a))
    }

    @Test
    fun anIncompleteForgetStillBlocksTheDeviceResetsItsStateAndEndsTheSession() {
        val w = world(a)
        w.trustPrefs.failCommit = { true } // recorded, but the pin file cannot be written
        assertEquals(DeviceForget.Result.Pending("pin"), w.flow.run(a))
        assertEquals("consistent with macOS", listOf("cancelQr:$a", "reset:$a", "report:$a", "end:$a"), w.calls)
        assertNull("blocked: untrusted although the pin is still on disk", w.registry.identityKey(a))
    }

    @Test
    fun onlyCompletedAndPendingTookEffect() {
        assertTrue(DeviceForget.Result.Completed.tookEffect)
        assertTrue(DeviceForget.Result.Pending("x").tookEffect)
        assertFalse(DeviceForget.Result.NotStarted.tookEffect)
        assertFalse(DeviceForget.Result.InvalidDeviceId.tookEffect)
    }

    @Test
    fun aFailureForOneDeviceDoesNotTouchTheStateOfAnother() {
        val w = world(a, b)
        w.flow.run(a)
        assertNotNull(w.registry.identityKey(b))
        assertTrue(w.calls.none { it.contains(b) })
    }

    // F-B1/A-5 (Android): the "pair again" list is cumulative, by id, only verified removals; texts say what happened.

    @Test
    fun aStoppedResetSaysHowManyWereVerifiedAndNeverClaimsNothingChanged() {
        val some = IdentityResetPlan.notCompletedMessage(removed = 2, notFullyRemoved = 1)
        assertTrue(some, some.contains("2 other device(s) were removed and must be paired again"))
        assertTrue(some, some.contains("identity was not reset"))
        assertFalse(some, some.contains("Nothing else"))
        val none = IdentityResetPlan.notCompletedMessage(removed = 0, notFullyRemoved = 3)
        assertTrue(none, none.contains("No device was verified as removed"))
    }

    @Test
    fun thePairAgainListAccumulatesByIdAndKeepsEqualNames() {
        val list = PairAgainList()
        list.record(mapOf(a to "Mac", b to "Mac"), blocked = emptySet())
        assertEquals(listOf("Mac", "Mac"), list.names())
        list.pairedAgain(a.uppercase()) // another spelling of the same id
        assertEquals("only that device left the list", listOf("Mac"), list.names())
        list.pairedAgain(c)
        assertEquals(listOf("Mac"), list.names())
        list.clear()
        assertEquals(emptyList<String>(), list.names())
    }

    @Test
    fun aBlockedDeviceIsListedOnlyOnceALaterAttemptFindsItRemoved() {
        val list = PairAgainList()
        list.record(mapOf(a to "Mac A", b to "Mac B"), blocked = setOf(b))
        assertEquals("B is not verified as removed", listOf("Mac A"), list.names())
        list.record(emptyMap(), blocked = emptySet()) // the retry: B's removal finished meanwhile, it is not in `paired`
        assertEquals(listOf("Mac A", "Mac B"), list.names())
        list.record(mapOf(c to "Mac C"), blocked = emptySet())
        assertEquals("accumulates, nothing is overwritten", listOf("Mac A", "Mac B", "Mac C"), list.names())
    }

    @Test
    fun repeatedResetsKeepWhatAnEarlierAttemptRemoved() {
        val w = world(a, b, c)
        var failing = setOf(b)
        val forget: (String) -> DeviceForget.Result = { id ->
            if (id in failing) DeviceForget.Result.NotStarted else w.deviceForget.forget(id)
        }
        fun attempt() = IdentityResetPlan.run(
            paired = w.registry.trustedDeviceIds(),
            forget = forget,
            finishPending = { w.deviceForget.resumePending().filterValues { it !is DeviceForget.Result.Completed }.keys + w.ledger.pending() },
            stillTrusted = { w.registry.readTrustedIdsFromStore() },
            hasStoredState = { w.registry.hasStoredState(it) || w.settings.hasDeviceState(it) },
            rotate = { true },
        )
        val list = PairAgainList()
        val names = mapOf(a to "Mac A", b to "Mac B", c to "Mac C")
        val firstPaired = w.registry.trustedDeviceIds()
        val first = attempt()
        assertEquals(IdentityResetPlan.Outcome.NotCompleted(listOf(b)), first)
        list.record(firstPaired.associateWith { names.getValue(it) }, setOf(b))
        assertEquals(listOf("Mac A", "Mac C"), list.names())
        failing = emptySet()
        val secondPaired = w.registry.trustedDeviceIds()
        assertEquals(IdentityResetPlan.Outcome.Completed, attempt())
        list.record(secondPaired.associateWith { names.getValue(it) }, emptySet())
        assertEquals(listOf("Mac A", "Mac B", "Mac C"), list.names())
        assertTrue(w.registry.trustedDeviceIds().isEmpty())
    }

    // L1: "pair again" lists only devices whose removal was confirmed; L2: the reset's device snapshot is not the cache.

    @Test
    fun notConfirmedMapsEveryOutcomeToTheDevicesThatAreNotVerifiedAsRemoved() {
        val paired = setOf(a, b, c)
        assertEquals(emptySet<String>(), IdentityResetPlan.notConfirmed(IdentityResetPlan.Outcome.Completed, paired))
        assertEquals(emptySet<String>(), IdentityResetPlan.notConfirmed(IdentityResetPlan.Outcome.RotationFailed, paired))
        assertEquals(setOf(b), IdentityResetPlan.notConfirmed(IdentityResetPlan.Outcome.NotCompleted(listOf(b)), paired))
        assertEquals("nothing could be verified: nothing is confirmed", paired,
            IdentityResetPlan.notConfirmed(IdentityResetPlan.Outcome.NotVerified, paired))
    }

    @Test
    fun theListMatchesTheRegistryAcrossCompletedNotStartedPendingAndNotVerified() {
        val w = world(a, b, c)
        val names = mapOf(a to "Mac a", b to "Mac b", c to "Mac c")
        val forget: (String) -> DeviceForget.Result = { id ->
            when (id) {
                a -> w.deviceForget.forget(a) // Completed
                b -> DeviceForget.Result.NotStarted // refused: still trusted
                else -> { w.trustPrefs.failCommit = { true }; w.deviceForget.forget(c) } // Pending: blocked, not finished
            }
        }
        val paired = w.registry.trustedDeviceIds()
        val outcome = IdentityResetPlan.run(
            paired = paired,
            forget = forget,
            finishPending = { w.deviceForget.resumePending().filterValues { it !is DeviceForget.Result.Completed }.keys + w.ledger.pending() },
            stillTrusted = { w.registry.readTrustedIdsFromStore() },
            hasStoredState = { w.registry.hasStoredState(it) || w.settings.hasDeviceState(it) },
            rotate = { true },
        )
        assertEquals(IdentityResetPlan.Outcome.NotCompleted(listOf(b, c)), outcome)
        val list = PairAgainList()
        list.record(names, IdentityResetPlan.notConfirmed(outcome, paired))
        assertEquals("only the device whose removal is confirmed", listOf("Mac a"), list.names())
        // The registry agrees: a is gone, b is trusted, c is blocked (hidden) but not removed.
        assertNull(w.registry.identityKey(a))
        assertNotNull(w.registry.identityKey(b))
        assertNull(w.registry.identityKey(c))
        assertTrue(w.registry.hasStoredState(c))
    }

    @Test
    fun aNotVerifiedResetConfirmsNoDeviceAndALaterAttemptThatFindsThemGoneListsThem() {
        val w = world(a, b)
        val names = mapOf(a to "Mac a", b to "Mac b")
        val paired = w.registry.trustedDeviceIds()
        val outcome = IdentityResetPlan.run(
            paired = paired, forget = { w.deviceForget.forget(it) },
            finishPending = { emptySet() }, stillTrusted = { null }, hasStoredState = { false }, rotate = { true },
        )
        assertEquals(IdentityResetPlan.Outcome.NotVerified, outcome)
        val list = PairAgainList()
        list.record(names, IdentityResetPlan.notConfirmed(outcome, paired))
        assertEquals("nothing is confirmed", emptyList<String>(), list.names())
        // The next attempt can read the store and finds both removed: now they are listed.
        list.record(emptyMap(), emptySet())
        assertEquals(listOf("Mac a", "Mac b"), list.names())
    }

    @Test
    fun aDeviceThatIsPairedAgainAndBlockedLeavesTheRemovedList() {
        val list = PairAgainList()
        list.record(mapOf(a to "Mac a"), emptySet())
        assertEquals(listOf("Mac a"), list.names())
        list.record(mapOf(a to "Mac a"), setOf(a)) // it is in the registry again and not fully removed
        assertEquals(emptyList<String>(), list.names())
    }

    @Test
    fun theSnapshotContainsAPinTheCacheMissesAndUnsupportedIdsAndFailsClosedOnAFailedRead() {
        assertEquals("stale cache misses b", setOf(a, b), IdentityResetPlan.snapshot(cached = setOf(a), persisted = setOf(b)))
        assertEquals("unsupported id stays", setOf("X.y"), IdentityResetPlan.snapshot(cached = emptySet(), persisted = setOf("X.y")))
        assertEquals("genuinely empty", emptySet<String>(), IdentityResetPlan.snapshot(cached = emptySet(), persisted = emptySet()))
        assertNull("a failed read: the reset does not start", IdentityResetPlan.snapshot(cached = setOf(a), persisted = null))
    }

    @Test
    fun theRealRegistrySnapshotSeesAStalePinAndExcludesAPendingOne() {
        val w = world(a, b)
        w.trustPrefs.edit().putString("peer.$c.identityKey", "k").commit() // written behind the cached flow
        assertEquals("the cache does not know c", setOf(a, b), w.registry.trustedDeviceIds())
        assertEquals(setOf(a, b, c), IdentityResetPlan.snapshot(w.registry.trustedDeviceIds(), w.registry.readTrustedIdsFromStore()))
        // A device with a pending revocation is hidden from the persisted read; the plan's ledger check blocks on it.
        // (The cached flow here still lists it because the ledger was written directly; forgetting it again is idempotent.)
        assertTrue(w.ledger.begin(a))
        assertEquals("hidden from the persisted read", setOf(b, c), w.registry.readTrustedIdsFromStore())
        assertTrue(IdentityResetPlan.snapshot(w.registry.trustedDeviceIds(), w.registry.readTrustedIdsFromStore())!!.containsAll(setOf(b, c)))
        assertEquals(setOf(a), w.ledger.pending())
    }
}
