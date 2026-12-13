package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * M1 (Android): Reset identity replaces the key only after every pairing was removed and verified, and never
 * before. These run the real [DeviceForget] over the same crash-aware preferences fake as [DurableForgetTest];
 * the coordinator's side effects (QR, UI, the Keystore call) are the two lambdas of [IdentityResetPlan.run].
 * Platform limit, not testable here: SharedPreferences cannot report that a file failed to load.
 */
class IdentityResetPlanTest {
    private val a = "11111111-1111-4111-8111-111111111111"
    private val b = "22222222-2222-4222-8222-222222222222"

    private class World {
        val trustDisk = DurablePreferences.Disk()
        val settingsDisk = DurablePreferences.Disk()
        val revokedDisk = DurablePreferences.Disk()
        val trustPrefs = DurablePreferences(trustDisk)
        val settingsPrefs = DurablePreferences(settingsDisk)
        val revokedPrefs = DurablePreferences(revokedDisk)
        val ledger = RevocationLedger(revokedPrefs)
        val registry = DeviceRegistry(AndroidTrustRegistry(trustPrefs, ledger))
        val settings = BridgeySettings(settingsPrefs, "Phone")
        val forget = DeviceForget(ledger, registry, settings) { }
        val calls = mutableListOf<String>()
    }

    private fun world(vararg ids: String): World = World().also { w ->
        ids.forEach { assertTrue(w.registry.remember(it, "Mac $it".take(8), "key-$it")) }
        w.trustPrefs.flush()
        w.trustPrefs.resetCommitCount()
    }

    private fun run(w: World, paired: Set<String> = w.registry.trustedDeviceIds(), rotateOk: Boolean = true,
                    stillTrusted: () -> Set<String>? = { w.registry.readTrustedIdsFromStore() },
                    hasStoredState: (String) -> Boolean = { w.registry.hasStoredState(it) || w.settings.hasDeviceState(it) }) =
        IdentityResetPlan.run(
            paired = paired,
            forget = { id -> w.calls += "forget:$id"; w.forget.forget(id) },
            finishPending = { w.forget.resumePending().filterValues { it !is DeviceForget.Result.Completed }.keys + w.ledger.pending() },
            stillTrusted = stillTrusted,
            hasStoredState = hasStoredState,
            rotate = { w.calls += "rotate"; rotateOk },
        )

    @Test
    fun aGenuinelyEmptyRegistryResetsNormally() {
        val w = world()
        assertEquals(IdentityResetPlan.Outcome.Completed, run(w))
        assertEquals(listOf("rotate"), w.calls)
    }

    @Test
    fun everyPairingIsRemovedAndVerifiedBeforeTheKeyIsReplaced() {
        val w = world(a, b)
        assertEquals(IdentityResetPlan.Outcome.Completed, run(w))
        assertEquals("rotation is last", listOf("forget:$a", "forget:$b", "rotate"), w.calls)
        assertTrue(w.registry.trustedDeviceIds().isEmpty())
        assertFalse(w.registry.hasStoredState(a))
        assertFalse(w.registry.hasStoredState(b))
    }

    @Test
    fun aForgetThatCouldNotBeRecordedStopsTheResetWithTheKeyUntouched() {
        val w = world(a, b)
        w.revokedPrefs.failCommit = { true } // the revocation cannot be written: Forget does not start
        val outcome = run(w)
        assertEquals(IdentityResetPlan.Outcome.NotCompleted(listOf(a, b)), outcome)
        assertFalse("the identity is not replaced", "rotate" in w.calls)
        assertEquals("no pairing was changed", setOf(a, b), w.registry.trustedDeviceIds())
    }

    @Test
    fun aRemovalThatIsOnlyPendingDoesNotLetTheKeyBeReplaced() {
        // A-1: being blocked by the ledger is not a removal. The pin file cannot be written, the retry fails too.
        val w = world(a)
        w.trustPrefs.failCommit = { true }
        assertEquals(DeviceForget.Result.Pending("pin"), w.forget.forget(a))
        val outcome = run(w)
        assertEquals(IdentityResetPlan.Outcome.NotCompleted(listOf(a)), outcome)
        assertFalse("the key must not be replaced", "rotate" in w.calls)
        assertNull("still hidden from authentication", w.registry.identityKey(a))
    }

    @Test
    fun anInterruptedRemovalIsFinishedByTheResetItselfAndThenTheKeyIsReplacedOnce() {
        val w = world(a)
        w.trustPrefs.failCommit = { it == 1 } // only the first pin write fails: Forget ends Pending
        assertEquals(DeviceForget.Result.Pending("pin"), w.forget.forget(a))
        w.trustPrefs.failCommit = { false } // the store works again: the reset's retry finishes the removal
        val outcome = run(w)
        assertEquals(IdentityResetPlan.Outcome.Completed, outcome)
        assertEquals(1, w.calls.count { it == "rotate" })
        assertTrue(w.ledger.pending().isEmpty())
        assertFalse(w.registry.hasStoredState(a))
        // Repeating it after the "crash" is safe.
        assertEquals(IdentityResetPlan.Outcome.Completed, run(w))
    }

    @Test
    fun aLedgerEntryThatSurvivesTheRetryBlocksTheKey() {
        val w = world()
        assertTrue(w.ledger.begin(b)) // a pending Forget of another device, whose cleanup cannot succeed
        w.trustPrefs.failCommit = { true }
        val outcome = run(w, paired = emptySet())
        assertEquals(IdentityResetPlan.Outcome.NotCompleted(listOf(b)), outcome)
        assertFalse("rotate" in w.calls)
    }

    @Test
    fun aStoredStateThatSurvivedTheForgetBlocksTheKey() {
        val w = world(a)
        val outcome = run(w, hasStoredState = { it == a }) // e.g. a grant the cleanup could not see
        assertEquals(IdentityResetPlan.Outcome.NotCompleted(listOf(a)), outcome)
        assertFalse("rotate" in w.calls)
    }

    @Test
    fun anUnsupportedIdInTheSnapshotStopsTheReset() {
        val w = world(a)
        val outcome = run(w, paired = setOf(a, "X.y"))
        assertEquals(IdentityResetPlan.Outcome.NotCompleted(listOf("X.y")), outcome)
        assertFalse("rotate" in w.calls)
    }

    @Test
    fun aPairingThatAppearedOrSurvivedAfterTheForgetsStopsTheReset() {
        val w = world(a)
        val outcome = run(w, stillTrusted = { setOf(b) }) // a fresh read finds a pin the snapshot did not have
        assertEquals(IdentityResetPlan.Outcome.NotCompleted(listOf(b)), outcome)
        assertFalse("rotate" in w.calls)
    }

    @Test
    fun aKeyThatCannotBeCreatedIsReportedAfterThePairingsAreGone() {
        val w = world(a, b)
        assertEquals(IdentityResetPlan.Outcome.RotationFailed, run(w, rotateOk = false))
        assertTrue(w.registry.trustedDeviceIds().isEmpty())
    }

    @Test
    fun retryingAfterAStoppedResetFinishesTheJob() {
        val w = world(a, b)
        w.revokedPrefs.failCommit = { true }
        assertTrue(run(w) is IdentityResetPlan.Outcome.NotCompleted)
        w.revokedPrefs.failCommit = { false }
        assertEquals(IdentityResetPlan.Outcome.Completed, run(w))
        assertEquals(1, w.calls.count { it == "rotate" })
    }

    // F-1: the verification reads the persisted preferences now, never the cached flow.

    @Test
    fun theStoreReadSeesGenuinelyEmptyPreferencesAsAnEmptySetNotAFailure() {
        val w = world()
        assertEquals(emptySet<String>(), w.registry.readTrustedIdsFromStore())
        assertEquals(IdentityResetPlan.Outcome.Completed, run(w))
    }

    @Test
    fun theStoreReadSeesAnExistingUuidPinAndAnUnsupportedIdWithoutSkippingEither() {
        val w = world(a)
        w.trustPrefs.edit().putString("peer.X.y.identityKey", "legacy").putString("peer.X.y.name", "Odd").commit()
        assertEquals("unsupported ids are not skipped", setOf(a, "X.y"), w.registry.readTrustedIdsFromStore())
        // The reset cannot complete while such a pin exists (A-7 stays open): it is refused, never ignored.
        val outcome = run(w)
        assertTrue(outcome is IdentityResetPlan.Outcome.NotCompleted)
        assertTrue("X.y" in (outcome as IdentityResetPlan.Outcome.NotCompleted).notRemoved)
        assertFalse("rotate" in w.calls)
    }

    @Test
    fun aPinWrittenBehindTheCachedFlowIsSeenByTheVerificationAndBlocksTheKey() {
        val w = world()
        assertEquals("the cache says nothing is paired", emptySet<String>(), w.registry.trustedDeviceIds())
        // A pin appears in the persisted preferences without going through the registry (the cache is now stale).
        w.trustPrefs.edit().putString("peer.$b.identityKey", "k").commit()
        assertEquals("the cache did not notice", emptySet<String>(), w.registry.trustedDeviceIds())
        assertEquals("the store read does", setOf(b), w.registry.readTrustedIdsFromStore())
        val outcome = run(w, paired = emptySet())
        assertEquals(IdentityResetPlan.Outcome.NotCompleted(listOf(b)), outcome)
        assertFalse("rotate" in w.calls)
    }

    @Test
    fun aFailedReadOfThePersistedStateFailsClosed() {
        val w = world(a)
        val outcome = run(w, stillTrusted = { null })
        assertEquals(IdentityResetPlan.Outcome.NotVerified, outcome)
        assertFalse("the key is not replaced when nothing can be verified", "rotate" in w.calls)
    }
}
