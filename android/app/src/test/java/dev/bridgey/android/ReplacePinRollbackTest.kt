package dev.bridgey.android

import java.util.Base64
import java.util.UUID
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * O-1 (docs/qr-pairing-v2/M2_3E_TRUST_REGISTRY_FAILURE_ANALYSIS.md): a QR pin write whose commit() fails must
 * leave the trust state, and what is published from it, exactly as it was. FlakyPreferences changes the
 * in-memory values first and then reports the failed write, like the real SharedPreferences.
 */
class ReplacePinRollbackTest {
    private val keyA = Base64.getEncoder().encodeToString(ByteArray(65) { 1 })
    private val keyB = Base64.getEncoder().encodeToString(ByteArray(65) { 2 })
    private val keyC = Base64.getEncoder().encodeToString(ByteArray(65) { 3 })
    private val id = UUID.randomUUID().toString()
    private val other = UUID.randomUUID().toString()

    private val preferences = FlakyPreferences()
    private val trust = AndroidTrustRegistry(preferences)

    /** A pin with all its metadata, as a connected Mac leaves it. */
    private fun pinnedWithMetadata(deviceId: String = id, key: String = keyA) {
        trust.save(deviceId, "Studio Mac", key)
        assertTrue(trust.updateMetadata(deviceId, "Studio Mac", "macos", "computer", 3, 1234L))
    }

    private fun snapshot() = preferences.all.toSortedMap()

    @Test
    fun aFailedReplacementPutsBackKeysOfAnotherSpellingOfTheIdAndOfEveryStoredType() {
        // Stored by an older build under the upper-case spelling, with keys the registry does not know today.
        val upper = id.uppercase()
        assertTrue(preferences.edit()
            .putString("peer.$upper.name", "Old Mac").putString("peer.$upper.identityKey", keyA).putLong("peer.$upper.lastSeen", 5L)
            .putInt("peer.$upper.protocolVersion", 7).putBoolean("peer.$upper.futureFlag", true)
            .putFloat("peer.$upper.futureScore", 1.5f).putStringSet("peer.$upper.futureSet", mutableSetOf("a", "b"))
            .commit())
        val before = snapshot()
        preferences.failCommits = true
        assertEquals(PinWriteResult.Failed, trust.replacePin(id, keyA, keyB, "New name", 99L))
        assertEquals("every key of the device is back, whatever its spelling or type", before, snapshot())
    }

    @Test
    fun aFailedCreateLeavesNoPinAnywhere() {
        preferences.failCommits = true
        assertEquals(PinWriteResult.Failed, trust.replacePin(id, null, keyA, "Studio Mac", 10L))
        assertNull(trust.identityKey(id))
        assertNull(trust.record(id))
        assertTrue("no key of the device is stored", preferences.all.keys.none { it.startsWith("peer.$id.") })
        assertFalse(trust.trustedDeviceIds.value.contains(id))
        assertTrue(trust.trustedDevices.value.none { it.id == id })
    }

    @Test
    fun aFailedReplacementKeepsTheOldKeyAndAllOldMetadata() {
        pinnedWithMetadata()
        val before = snapshot()
        preferences.failCommits = true
        assertEquals(PinWriteResult.Failed, trust.replacePin(id, keyA, keyB, "Other name", 99L))
        assertEquals(keyA, trust.identityKey(id))
        assertEquals(before, snapshot())
        val record = trust.record(id)!!
        assertEquals("macos", record.platform)
        assertEquals("computer", record.deviceType)
        assertEquals(3, record.protocolVersion)
        assertEquals(1234L, record.lastSeenMillis)
        assertEquals("Studio Mac", record.name)
        assertTrue(trust.trustedDeviceIds.value.contains(id))
    }

    @Test
    fun aFailedRefreshKeepsTheOldLastSeenAndName() {
        pinnedWithMetadata()
        val before = snapshot()
        preferences.failCommits = true
        assertEquals(PinWriteResult.Failed, trust.replacePin(id, keyA, keyA, "Ignored", 99L))
        assertEquals(before, snapshot())
        assertEquals(1234L, trust.record(id)!!.lastSeenMillis)
    }

    @Test
    fun whenTheRollbackCommitFailsToo_theOldStateIsStillWhatIsPublished() {
        pinnedWithMetadata()
        val before = snapshot()
        preferences.failCommits = true // both the write and the rollback report a failed disk write
        assertEquals(PinWriteResult.Failed, trust.replacePin(id, keyA, keyB, "Other name", 99L))
        assertEquals(keyA, trust.identityKey(id))
        assertEquals(before, snapshot())
        assertEquals(setOf(id), trust.trustedDeviceIds.value)
    }

    @Test
    fun whenTheRollbackCommitFailsToo_aFailedCreateStillLeavesNothing() {
        preferences.failCommits = true
        assertEquals(PinWriteResult.Failed, trust.replacePin(id, null, keyA, "Studio Mac", 10L))
        assertNull(trust.identityKey(id))
        assertTrue(trust.trustedDeviceIds.value.isEmpty())
    }

    @Test
    fun onlyTheFirstCommitFailsAndTheRollbackSucceeds() {
        pinnedWithMetadata()
        val before = snapshot()
        var commits = 0
        preferences.failCommits = true
        preferences.onCommit = { commits++; preferences.failCommits = false }
        assertEquals(PinWriteResult.Failed, trust.replacePin(id, keyA, keyB, "Other name", 99L))
        assertEquals("one write and one rollback", 2, commits)
        assertEquals(before, snapshot())
    }

    @Test
    fun otherDevicesAndTheirPinsAreUntouchedByAFailedWrite() {
        pinnedWithMetadata(other, keyC)
        pinnedWithMetadata()
        val otherBefore = preferences.all.filterKeys { it.startsWith("peer.$other.") }
        preferences.failCommits = true
        assertEquals(PinWriteResult.Failed, trust.replacePin(id, keyA, keyB, "x", 99L))
        assertEquals(otherBefore, preferences.all.filterKeys { it.startsWith("peer.$other.") })
        assertEquals(keyC, trust.identityKey(other))
        assertEquals(setOf(id, other), trust.trustedDeviceIds.value)
    }

    @Test
    fun aFailedCreateOfOneDeviceDoesNotDisturbAnotherPinnedDevice() {
        pinnedWithMetadata(other, keyC)
        val otherBefore = preferences.all.filterKeys { it.startsWith("peer.$other.") }
        preferences.failCommits = true
        assertEquals(PinWriteResult.Failed, trust.replacePin(id, null, keyA, "Studio Mac", 10L))
        assertEquals(otherBefore, preferences.all.filterKeys { it.startsWith("peer.$other.") })
        assertEquals(setOf(other), trust.trustedDeviceIds.value)
    }

    @Test
    fun compareAndSetAfterAFailureStillExpectsTheOldKey() {
        pinnedWithMetadata()
        preferences.failCommits = true
        assertEquals(PinWriteResult.Failed, trust.replacePin(id, keyA, keyB, "x", 99L))
        preferences.failCommits = false
        assertEquals("the new key was never pinned", PinWriteResult.Failed, trust.replacePin(id, keyB, keyC, "x", 100L))
        assertEquals(PinWriteResult.Replaced(id), trust.replacePin(id, keyA, keyB, "x", 100L))
        assertEquals(keyB, trust.identityKey(id))
    }

    @Test
    fun compareAndSetAfterAFailedCreateStillExpectsNoPin() {
        preferences.failCommits = true
        assertEquals(PinWriteResult.Failed, trust.replacePin(id, null, keyA, "Studio Mac", 10L))
        preferences.failCommits = false
        assertEquals(PinWriteResult.Failed, trust.replacePin(id, keyA, keyA, "Studio Mac", 11L))
        assertEquals(PinWriteResult.Created(id), trust.replacePin(id, null, keyA, "Studio Mac", 12L))
        assertEquals(keyA, trust.identityKey(id))
    }

    @Test
    fun theSuccessfulPathIsUnchanged() {
        assertEquals(PinWriteResult.Created(id), trust.replacePin(id, null, keyA, "Studio Mac", 10L))
        assertEquals(PinWriteResult.Refreshed(id), trust.replacePin(id, keyA, keyA, "Ignored", 20L))
        assertEquals(20L, trust.record(id)!!.lastSeenMillis)
        assertEquals("Studio Mac", trust.record(id)!!.name)
        trust.updateMetadata(id, "Studio Mac", "macos", "computer", 3, 30L)
        assertEquals(PinWriteResult.Replaced(id), trust.replacePin(id, keyA, keyB, "Ignored", 40L))
        val record = trust.record(id)!!
        assertEquals(keyB, record.identityKey)
        assertNull("a replacement drops the old metadata", record.platform)
        assertEquals("Studio Mac", record.name)
        assertEquals(40L, record.lastSeenMillis)
    }

    @Test
    fun aFailedWriteThroughTheCoordinatorUnitLeavesNoPinAndNoEffectBeyondTheRecord() {
        val registry = DeviceRegistry(trust)
        val tx = TrustTransactions(registry)
        val calls = mutableListOf<String>()
        val effects = object : QrPinEffects {
            override fun recorded(result: PinWriteResult) { calls += "recorded:${result.javaClass.simpleName}" }
            override fun endSessionsOf(deviceId: String) { calls += "end" }
            override fun resetDeviceState(deviceId: String) { calls += "reset" }
        }
        preferences.failCommits = true
        assertFalse(tx.commitQrPin(QrPhonePinWrite(id, null, keyA, "Studio Mac", replaces = false), 10L, effects))
        assertEquals(listOf("recorded:Failed"), calls)
        assertNull(registry.identityKey(id))
        assertEquals(TrustEvaluation.UNKNOWN, registry.evaluate(id, keyA))
        assertFalse(tx.confirmSession({ true }, { true }, { false }, id, keyA, "Studio Mac"))
    }
}
