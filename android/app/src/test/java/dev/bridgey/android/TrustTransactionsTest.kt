package dev.bridgey.android

import java.util.Base64
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * M2.3c: the real pin transactions of the phone's coordinator (QR pin write, Forget, completion guard)
 * called without a coordinator: docs/qr-pairing-v2/M2_3B_COORDINATOR_TEST_SEAM_DESIGN.md §5.1.
 */
class TrustTransactionsTest {
    private val keyA = Base64.getEncoder().encodeToString(ByteArray(65) { 1 })
    private val keyB = Base64.getEncoder().encodeToString(ByteArray(65) { 2 })
    private val mac = UUID.randomUUID().toString()

    private class Recorder : QrPinEffects {
        val calls = mutableListOf<String>()
        override fun recorded(result: PinWriteResult) { calls += "recorded:${result.javaClass.simpleName}" }
        override fun endSessionsOf(deviceId: String) { calls += "end:$deviceId" }
        override fun resetDeviceState(deviceId: String) { calls += "reset:$deviceId" }
    }

    private class Fixture(val preferences: FlakyPreferences = FlakyPreferences()) {
        val trust = AndroidTrustRegistry(preferences)
        val registry = DeviceRegistry(trust)
        val tx = TrustTransactions(registry)
        /** Forget as the coordinator runs it: the registry's N4 removal under the trust lock. */
        fun forget(id: String): Boolean = tx.underLock { registry.forget(id) }
    }

    private fun write(expectedKey: String?, key: String = keyA, id: String = mac) =
        QrPhonePinWrite(id, expectedKey, key, "Studio Mac", replaces = expectedKey != null)

    private fun confirm(f: Fixture, owns: Boolean = true, mustBePinned: Boolean = true, writes: Boolean = false, key: String = keyA) =
        f.tx.confirmSession({ owns }, { mustBePinned }, { writes }, mac, key, "Studio Mac")

    @Test
    fun theCompletionGuardRefusesAndPinsNothingForADeviceWithAPendingForget() {
        val ledger = RevocationLedger(FlakyPreferences())
        val trust = AndroidTrustRegistry(FlakyPreferences(), ledger)
        val tx = TrustTransactions(DeviceRegistry(trust))
        trust.save(mac, "Studio Mac", keyA) // a pin that exists before the Forget began (QR path: must be pinned)
        assertTrue(ledger.begin(mac))
        assertFalse("QR path: the pin is no longer evaluated as trusted", tx.confirmSession({ true }, { true }, { false }, mac, keyA, "Studio Mac"))
        assertFalse("legacy path: the write is refused", tx.confirmSession({ true }, { false }, { true }, mac, keyB, "Studio Mac"))
        assertNull(trust.identityKey(mac))
    }

    @Test
    fun aQrPinWriteForADeviceWithAPendingForgetIsRefusedAndPinsNothing() {
        // Durable Forget (N4) + QR: a Forget that began and is not verified complete blocks a new pin (integration check).
        val ledger = RevocationLedger(FlakyPreferences())
        assertTrue(ledger.begin(mac))
        val trust = AndroidTrustRegistry(FlakyPreferences(), ledger)
        val tx = TrustTransactions(DeviceRegistry(trust))
        val effects = Recorder()
        assertFalse(tx.commitQrPin(write(null), 1_000L, effects))
        assertEquals(listOf("recorded:Failed"), effects.calls)
        assertNull("nothing was pinned", trust.identityKey(mac))
    }

    @Test
    fun aSuccessfulPairingWritesOnePinThenEndsOlderSessionsAndTheGuardPasses() {
        val f = Fixture()
        val effects = Recorder()
        assertTrue(f.tx.commitQrPin(write(null), 10L, effects))
        assertEquals(listOf("recorded:Created", "end:$mac"), effects.calls)
        assertEquals(keyA, f.trust.identityKey(mac))
        assertTrue(confirm(f))
    }

    @Test
    fun aFailedPinWriteReportsFailureAndRunsNoEffectBeyondTheRecord() {
        val f = Fixture(FlakyPreferences().apply { failCommits = true })
        val effects = Recorder()
        assertFalse(f.tx.commitQrPin(write(null), 10L, effects))
        assertEquals(listOf("recorded:Failed"), effects.calls)
        assertNull("a failed write leaves no pin (O-1)", f.trust.identityKey(mac))
        assertFalse(confirm(f))
    }

    @Test
    fun forgetDuringFinishingLeavesNoPinAndTheGuardRefuses() {
        val f = Fixture()
        assertTrue(f.tx.commitQrPin(write(null), 10L, Recorder()))
        assertTrue(f.forget(mac))
        assertNull(f.trust.identityKey(mac))
        assertFalse(confirm(f))
        assertNull("the guard of a QR session never writes a pin", f.trust.identityKey(mac))
    }

    @Test
    fun forgetBeforeARefreshCommitMakesTheCommitFail() {
        val f = Fixture()
        assertTrue(f.tx.commitQrPin(write(null), 10L, Recorder()))
        assertTrue(f.forget(mac))
        val effects = Recorder()
        assertFalse(f.tx.commitQrPin(write(keyA), 11L, effects))
        assertEquals(listOf("recorded:Failed"), effects.calls)
        assertNull(f.trust.identityKey(mac))
    }

    @Test
    fun aSessionThatNoLongerOwnsItsDeviceIdIsRefusedAndTheGuardWritesNothing() {
        val f = Fixture()
        assertTrue(f.tx.commitQrPin(write(null), 10L, Recorder()))
        assertFalse(confirm(f, owns = false, writes = true))
        assertEquals("the pin stays", keyA, f.trust.identityKey(mac))
    }

    @Test
    fun theGuardRefusesAKeyOtherThanThePin() {
        val f = Fixture()
        assertTrue(f.tx.commitQrPin(write(null), 10L, Recorder()))
        assertFalse(confirm(f, key = keyB))
        assertEquals(keyA, f.trust.identityKey(mac))
    }

    @Test
    fun aReconnectOfAnUnpinnedDeviceWritesThePinOnlyWhenItIsNotAnIdentityMismatch() {
        val f = Fixture()
        assertTrue(confirm(f, mustBePinned = false, writes = true))
        assertEquals(keyA, f.trust.identityKey(mac))
        assertFalse(confirm(f, mustBePinned = false, writes = true, key = keyB))
        assertEquals(keyA, f.trust.identityKey(mac))
    }

    @Test
    fun aReconnectCompletingAfterForgetOfAConfirmedPairedSessionCannotPinTheDeviceAgain() {
        val f = Fixture()
        f.trust.save(mac, "Studio Mac", keyA)
        assertTrue(f.forget(mac))
        assertFalse(confirm(f, mustBePinned = true, writes = true))
        assertNull(f.trust.identityKey(mac))
    }

    @Test
    fun repeatingTheSameCommitFailsBecauseTheDeviceIsAlreadyPinned() {
        val f = Fixture()
        assertTrue(f.tx.commitQrPin(write(null), 10L, Recorder()))
        val effects = Recorder()
        assertFalse(f.tx.commitQrPin(write(null), 11L, effects))
        assertEquals(listOf("recorded:Failed"), effects.calls)
        assertEquals(keyA, f.trust.identityKey(mac))
    }

    @Test
    fun aReplacementRunsTheEffectsInOrderAndTheNewKeyIsPinned() {
        val f = Fixture()
        f.trust.save(mac, "Studio Mac", keyA)
        val effects = Recorder()
        assertTrue(f.tx.commitQrPin(write(keyA, key = keyB), 12L, effects))
        assertEquals(listOf("recorded:Replaced", "end:$mac", "reset:$mac"), effects.calls)
        assertEquals(keyB, f.trust.identityKey(mac))
    }

    @Test
    fun effectsRunAfterTheLockIsReleased() {
        val f = Fixture()
        val pool = Executors.newSingleThreadExecutor()
        try {
            val effects = object : QrPinEffects {
                override fun recorded(result: PinWriteResult) {
                    // another thread takes the lock: it would block if the effect still held it
                    assertTrue(pool.submit<Boolean> { f.forget(mac) }.get(2, TimeUnit.SECONDS))
                }
                override fun endSessionsOf(deviceId: String) {}
                override fun resetDeviceState(deviceId: String) {}
            }
            assertTrue(f.tx.commitQrPin(write(null), 10L, effects))
            assertNull("the forget in the effect ran after the write", f.trust.identityKey(mac))
        } finally {
            pool.shutdownNow()
        }
    }

    @Test
    fun forgetWaitsForAGuardHoldingTheLockAndThenWins() {
        val f = Fixture()
        f.trust.save(mac, "Studio Mac", keyA)
        val inGuard = CountDownLatch(1)
        val release = CountDownLatch(1)
        val forgetDone = CountDownLatch(1)
        val guardResult = AtomicBoolean()
        val pool = Executors.newFixedThreadPool(2)
        try {
            pool.submit {
                guardResult.set(f.tx.confirmSession({ inGuard.countDown(); release.await(5, TimeUnit.SECONDS); true }, { true }, { false }, mac, keyA, "Studio Mac"))
            }
            assertTrue(inGuard.await(2, TimeUnit.SECONDS))
            pool.submit { f.forget(mac); forgetDone.countDown() }
            assertFalse("forget waits while the guard holds the lock", forgetDone.await(300, TimeUnit.MILLISECONDS))
            assertNotNull("the pin is still there during the guard", f.trust.identityKey(mac))
            release.countDown()
            assertTrue(forgetDone.await(2, TimeUnit.SECONDS))
            assertTrue("the guard that held the lock saw the pin", guardResult.get())
            assertNull(f.trust.identityKey(mac))
            assertFalse("a guard after the forget refuses", confirm(f))
        } finally {
            pool.shutdownNow()
        }
    }

    @Test
    fun forgetWaitsForACommitInsideItsStorageWriteAndThenRemovesThePin() {
        val prefs = FlakyPreferences()
        val f = Fixture(prefs)
        val inCommit = CountDownLatch(1)
        val release = CountDownLatch(1)
        val forgetDone = CountDownLatch(1)
        val commitResult = AtomicBoolean()
        val first = AtomicBoolean(true)
        prefs.onCommit = {
            if (first.getAndSet(false)) { inCommit.countDown(); release.await(5, TimeUnit.SECONDS) }
        }
        val pool = Executors.newFixedThreadPool(2)
        try {
            pool.submit { commitResult.set(f.tx.commitQrPin(write(null), 10L, Recorder())) }
            assertTrue(inCommit.await(2, TimeUnit.SECONDS))
            pool.submit { f.forget(mac); forgetDone.countDown() }
            assertFalse("forget waits while the write holds the lock", forgetDone.await(300, TimeUnit.MILLISECONDS))
            release.countDown()
            assertTrue(forgetDone.await(2, TimeUnit.SECONDS))
            assertTrue(commitResult.get())
            assertNull("forget after the commit leaves no pin", f.trust.identityKey(mac))
        } finally {
            pool.shutdownNow()
        }
    }

    @Test
    fun stressRefreshCommitAgainstForgetNeverLeavesAPinAfterForget() {
        repeat(200) {
            val f = Fixture()
            f.trust.save(mac, "Studio Mac", keyA)
            val start = CountDownLatch(1)
            val pool = Executors.newFixedThreadPool(2)
            try {
                val commit = pool.submit<Boolean> { start.await(); f.tx.commitQrPin(write(keyA), 5L, Recorder()) }
                val forget = pool.submit<Boolean> { start.await(); f.forget(mac) }
                start.countDown()
                val committed = commit.get(5, TimeUnit.SECONDS)
                assertTrue(forget.get(5, TimeUnit.SECONDS))
                // Forget either ran first (the commit failed) or after the commit; the pin is gone in both.
                assertNull(f.trust.identityKey(mac))
                if (!committed) assertNull(f.trust.record(mac))
            } finally {
                pool.shutdownNow()
            }
        }
    }
}
