package dev.bridgey.android

import android.content.SharedPreferences
import java.util.Base64
import java.util.UUID
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Forget must report what really happened (B-01 of docs/qr-pairing-v2/V1_BASELINE_ANALYSIS.md): the pin is
 * removed with commit() and a failed commit leaves the pin trusted and reports failure.
 */
class ForgetReliabilityTest {
    private val keyA = Base64.getEncoder().encodeToString(ByteArray(65) { 1 })
    private val keyB = Base64.getEncoder().encodeToString(ByteArray(65) { 2 })

    private fun pinned(preferences: SharedPreferences = InMemoryPreferences()): Triple<AndroidTrustRegistry, String, SharedPreferences> {
        val trust = AndroidTrustRegistry(preferences)
        val id = UUID.randomUUID().toString()
        trust.save(id, "Studio Mac", keyA)
        assertTrue(trust.updateMetadata(id, "Studio Mac", "macos", "computer", 1, 1234L))
        return Triple(trust, id, preferences)
    }

    @Test
    fun forgetRemovesThePinAndItsMetadataAndReportsSuccess() {
        val (trust, id, preferences) = pinned()
        assertTrue(trust.remove(id))
        assertNull(trust.identityKey(id))
        assertNull(trust.record(id))
        assertFalse(trust.trustedDeviceIds.value.contains(id))
        assertTrue("no key of the device is left", preferences.all.keys.none { it.startsWith("peer.$id.") })
    }

    @Test
    fun aFailedCommitKeepsThePinAndReportsFailure() {
        val preferences = FlakyPreferences()
        val (trust, id, _) = pinned(preferences)
        val before = trust.record(id)
        assertNotNull(before)

        preferences.failCommits = true
        assertFalse("Forget must not report success while the pin remains", trust.remove(id))

        assertEquals("the pin is still trusted", keyA, trust.identityKey(id))
        assertEquals("every field of the record is back, typed", before, trust.record(id))
        assertTrue(trust.trustedDeviceIds.value.contains(id))
        assertEquals(listOf("Studio Mac"), trust.trustedDevices.value.map { it.name })
    }

    @Test
    fun forgetCanBeRepeatedAfterAFailure() {
        val preferences = FlakyPreferences()
        val (trust, id, _) = pinned(preferences)
        preferences.failCommits = true
        assertFalse(trust.remove(id))
        preferences.failCommits = false
        assertTrue(trust.remove(id))
        assertNull(trust.identityKey(id))
        assertFalse(trust.trustedDeviceIds.value.contains(id))
    }

    @Test
    fun aFailedRemovalDoesNotTouchOtherPins() {
        val preferences = FlakyPreferences()
        val (trust, id, _) = pinned(preferences)
        val other = UUID.randomUUID().toString()
        trust.save(other, "Work Mac", keyB)
        preferences.failCommits = true
        assertFalse(trust.remove(id))
        assertEquals(keyB, trust.identityKey(other))
        assertEquals(setOf(id, other), trust.trustedDeviceIds.value)
    }

    @Test
    fun removingADeviceThatIsNotPinnedIsNotAFailure() {
        val preferences = FlakyPreferences()
        val trust = AndroidTrustRegistry(preferences)
        preferences.failCommits = true
        assertTrue(trust.remove(UUID.randomUUID().toString()))
    }

    @Test
    fun theDeviceRegistryReportsTheOutcomeOfForget() {
        val preferences = FlakyPreferences()
        val (trust, id, _) = pinned(preferences)
        val registry = DeviceRegistry(trust)
        preferences.failCommits = true
        assertFalse(registry.forget(id))
        assertEquals("still pinned: evaluate sees the key", TrustEvaluation.TRUSTED, registry.evaluate(id, keyA))
        preferences.failCommits = false
        assertTrue(registry.forget(id))
        assertEquals(TrustEvaluation.UNKNOWN, registry.evaluate(id, keyA))
    }
}
