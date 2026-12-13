package dev.bridgey.android

import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * S-2: finishing pending Forgets (at start, and in Reset Identity) must not run concurrently with a user's Forget of the same device. A deterministic interleaving: the user's Forget
 * is held inside its own sequence (after the pin and the grants are gone, before the ledger entry is completed) while the pending-Forget finisher is started on another thread.
 * This is a JVM simulation of the ordering with the real [DeviceForget], [RevocationLedger] and [TrustTransactions]; it does not prove anything about a real process kill.
 */
class ResumePendingForgetsRaceTest {
    private val mac = "11111111-1111-4111-8111-111111111111"

    @Test
    fun aPendingForgetFinisherCannotCompleteTheEntryWhileAUserForgetOfTheSameDeviceIsInFlight() {
        val disk = DurablePreferences.Disk(); val settingsDisk = DurablePreferences.Disk(); val revokedDisk = DurablePreferences.Disk()
        val ledger = RevocationLedger(DurablePreferences(revokedDisk))
        val trustRegistry = AndroidTrustRegistry(DurablePreferences(disk), ledger)
        val registry = DeviceRegistry(trustRegistry)
        val settings = BridgeySettings(DurablePreferences(settingsDisk), "Phone")
        assertTrue(registry.remember(mac, "Mac", "key-of-mac"))

        val insideUserForget = CountDownLatch(1)
        val releaseUserForget = CountDownLatch(1)
        val first = AtomicBoolean(true)
        val forget = DeviceForget(ledger, registry, settings) {
            if (first.compareAndSet(true, false)) { insideUserForget.countDown(); releaseUserForget.await(10, TimeUnit.SECONDS) }
        }
        val trust = TrustTransactions(registry)

        // A Forget interrupted earlier left an entry for the device (the pin may still exist).
        assertTrue(ledger.begin(mac))

        val userForget = Thread { trust.underLock { forget.forget(mac) } }
        userForget.start()
        assertTrue("the user's Forget reached the middle of its sequence", insideUserForget.await(5, TimeUnit.SECONDS))

        val finisherDone = AtomicBoolean(false)
        val finisher = Thread { resumePendingForgets(trust, forget); finisherDone.set(true) }
        finisher.start()
        Thread.sleep(300)                                   // long enough for an unguarded finisher to run to the end

        assertFalse("the finisher waits for the trust lock", finisherDone.get())
        assertTrue("the entry is still there: the user's Forget has not finished", ledger.isPending(mac))

        releaseUserForget.countDown()
        userForget.join(5000); finisher.join(5000)
        assertTrue(finisherDone.get())
        assertFalse(ledger.isPending(mac))
        assertNull(registry.identityKey(mac))
        assertEquals(emptyMap<String, DeviceForget.Result>(), ledger.pending().associateWith { DeviceForget.Result.NotStarted })
    }
}
