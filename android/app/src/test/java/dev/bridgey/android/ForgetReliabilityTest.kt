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
 * Forget must report what really happened: the pin and all its keys are removed with commit() (N4, Durable Forget).
 * The old B-01 rule (a failed commit leaves the pin trusted) was superseded by N4: a failed removal records a
 * revocation, keeps the device untrusted and is retried (DurableForgetTest, ForgetFlowTest).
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

}
