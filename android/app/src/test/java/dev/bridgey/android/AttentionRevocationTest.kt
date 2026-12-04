package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Integration of Durable Forget (N4) with Multi-Mac Attention: a Mac whose Forget has begun is hidden by the ledger
 * and must not be an attention candidate, so neither it nor the notifications and media that follow the attention
 * Mac can be routed to it. Candidates are built exactly as the coordinator does: from `trustedDeviceIds()`.
 *
 * Seam: the notification and media targets read [AttentionTracker.target] (PairingCoordinator.refreshAttention); this
 * test covers the registry -> candidates -> tracker chain, not the private coordinator wiring.
 */
class AttentionRevocationTest {
    private val hidden = "11111111-1111-4111-8111-111111111111"
    private val kept = "22222222-2222-4222-8222-222222222222"

    private fun candidates(registry: DeviceRegistry): List<AttentionCandidate> = registry.trustedDeviceIds().mapNotNull { id ->
        // Every Mac is connected over TCP and offers phone alerts, so only trust can exclude one.
        attentionCandidate(id, sessionOrder = if (id == hidden) 0 else 1, sessionOffers = true, lastSessionOffers = false, ble = true)
    }

    private class World {
        val trustPrefs = DurablePreferences(DurablePreferences.Disk())
        val ledger = RevocationLedger(DurablePreferences(DurablePreferences.Disk()))
        val registry = DeviceRegistry(AndroidTrustRegistry(trustPrefs, ledger))
        val settings = BridgeySettings(InMemoryPreferences(), "Phone")
        val forget = DeviceForget(ledger, registry, settings) { }
        val tracker = AttentionTracker()
    }

    /** Two paired Macs. A Forget of [hidden] then ends as Pending: the revocation is recorded, the pin file cannot be written. */
    private fun setup(): World {
        val w = World()
        assertTrue(w.registry.remember(hidden, "Hidden", "key-hidden"))
        assertTrue(w.registry.remember(kept, "Kept", "key-kept"))
        w.trustPrefs.flush()
        return w
    }

    private fun pending(w: World, id: String) {
        w.trustPrefs.failCommit = { true }
        assertTrue(w.forget.forget(id) is DeviceForget.Result.Pending)
    }

    @Test
    fun aMacWithAPendingRevocationIsNeverAnAttentionCandidateOrTarget() {
        val w = setup()
        val (registry, tracker) = w.registry to w.tracker
        // Before: the earlier-connected Mac is the best candidate.
        assertEquals(hidden, tracker.evaluate(candidates(registry), 1_000L).target)

        pending(w, hidden) // Forget began and did not complete
        assertTrue("the pin is still on disk, only hidden", w.trustPrefs.all.keys.any { it.contains(hidden) })
        val ids = candidates(registry).map { it.deviceId }
        assertFalse("a hidden Mac must not be a candidate: $ids", hidden in ids)
        assertEquals(listOf(kept), ids)
        assertEquals("attention moves off the hidden Mac", kept, tracker.evaluate(candidates(registry), 2_000L).target)
        assertFalse("a claim by the hidden Mac is refused", tracker.claim(hidden, candidates(registry), 3_000L))
        assertEquals(kept, tracker.target)
    }

    @Test
    fun withNoOtherMacTheHiddenOneLeavesAttentionEmpty() {
        val w = setup()
        pending(w, hidden)
        pending(w, kept)
        assertTrue(candidates(w.registry).isEmpty())
        assertNull(w.tracker.evaluate(candidates(w.registry), 5_000L).target)
    }

    @Test
    fun anotherSpellingOfAPendingIdIsHiddenToo() {
        val w = setup()
        pending(w, hidden.uppercase())
        assertFalse(hidden in candidates(w.registry).map { it.deviceId })
    }
}
