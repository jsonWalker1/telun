package dev.bridgey.android

import java.util.Base64
import java.util.UUID
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Durable Forget when the revocation ledger itself cannot be written (integration review, finding 1):
 * a ledger that cannot record the Forget must report NotStarted and delete nothing; a ledger that cannot be
 * cleared after a verified removal must report Pending (the device stays untrusted, the entry is retried).
 */
class ForgetLedgerFailureTest {
    private val key = Base64.getEncoder().encodeToString(ByteArray(65) { 1 })
    private val mac = UUID.randomUUID().toString()

    private class World {
        val trustPrefs = FlakyPreferences()
        val ledgerPrefs = FlakyPreferences()
        val ledger = RevocationLedger(ledgerPrefs)
        val trust = AndroidTrustRegistry(trustPrefs, ledger)
        val registry = DeviceRegistry(trust)
        val forget = DeviceForget(ledger, registry, BridgeySettings(FlakyPreferences(), "Phone")) { }
    }

    @Test
    fun aLedgerThatCannotRecordTheForgetStartsNothingAndDeletesNothing() {
        val w = World()
        assertTrue(w.registry.remember(mac, "Studio Mac", key))
        val before = w.trustPrefs.all.toSortedMap()
        w.ledgerPrefs.failCommits = true
        assertEquals(DeviceForget.Result.NotStarted, w.forget.forget(mac))
        assertEquals("no key of the device was touched", before, w.trustPrefs.all.toSortedMap())
    }

    @Test
    fun aLedgerThatCannotBeClearedAfterTheRemovalReportsPendingAndTheDeviceStaysUntrusted() {
        val w = World()
        assertTrue(w.registry.remember(mac, "Studio Mac", key))
        // Assumes that `RevocationLedger.begin` does exactly one commit: the first (begin) succeeds, the hook then
        // makes every later one (complete) fail. If begin ever commits twice this test fails with a misleading step.
        w.ledgerPrefs.onCommit = { w.ledgerPrefs.failCommits = true }
        val result = w.forget.forget(mac)
        assertTrue("was $result", result is DeviceForget.Result.Pending)
        assertEquals("ledger", (result as DeviceForget.Result.Pending).failedStep)
        assertTrue("the pin was removed", w.trustPrefs.all.keys.none { it.startsWith("peer.$mac.") })
        assertNull(w.trust.identityKey(mac))
        // Not asserted: whether the device can be paired again in this process. After a failed commit() the
        // in-memory ledger entry is already gone while the disk keeps it (integration review, finding 1B); the
        // next start finishes the Forget again, so the failure is fail-closed but costs availability.
    }
}
