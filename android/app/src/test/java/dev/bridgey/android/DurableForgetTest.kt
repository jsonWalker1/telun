package dev.bridgey.android

import android.content.SharedPreferences
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * N4: Forget is durable, ordered, idempotent and explicit about failure. The fake preferences separate what a
 * running process sees from what is on disk: `apply()` reaches only memory until something flushes, `commit()`
 * flushes everything and can be made to fail, and [DurablePreferences.reopen] is a process kill (the new process
 * sees only the disk). That is the property the production code depends on and what `InMemoryPreferences` hides.
 */
class DurableForgetTest {
    private val mac = "11111111-1111-4111-8111-111111111111"
    private val other = "22222222-2222-4222-8222-222222222222"
    private val key = "key-of-mac"
    private val otherKey = "key-of-other"

    private class Disk {
        val trust = DurablePreferences.Disk()
        val settings = DurablePreferences.Disk()
        val revoked = DurablePreferences.Disk()
    }

    /** One "process": registry, settings, ledger and the Forget operation on top of the shared disk. */
    private class Process(disk: Disk, val queued: MutableSet<String> = mutableSetOf()) {
        val trustPrefs = DurablePreferences(disk.trust)
        val settingsPrefs = DurablePreferences(disk.settings)
        val revokedPrefs = DurablePreferences(disk.revoked)
        val ledger = RevocationLedger(revokedPrefs)
        val trust = AndroidTrustRegistry(trustPrefs, ledger)
        val registry = DeviceRegistry(trust)
        val settings = BridgeySettings(settingsPrefs, "Phone")
        val forget = DeviceForget(ledger, registry, settings) { queued.remove(it) }
    }

    private fun pair(p: Process, id: String, identityKey: String, name: String) {
        assertTrue(p.registry.remember(id, name, identityKey))
        p.trust.updateMetadata(id, name, "macos", "computer", 1, 1000L)
    }

    private fun grant(p: Process, id: String) {
        p.settings.setForDevice(id, BridgeyFeature.KVM_INPUT, true)
        p.settings.setForDevice(id, BridgeyFeature.REMOTE_SCREEN_SHARE, true)
        p.settings.setPhoneAppsMac(id, true)
        p.settings.setLegacyFeaturesDevice(id)
        p.settings.setDirectCallDevice(id)
        p.settings.saveLinkCapabilityRecord(id, """{"v":1,"features":{"clipboard":true}}""")
    }

    private fun flushAll(p: Process) {
        // The app's `apply()` writes become durable eventually; a test that wants them on disk says so.
        p.trustPrefs.flush(); p.settingsPrefs.flush(); p.revokedPrefs.flush()
    }

    private fun setup(): Pair<Disk, Process> {
        val disk = Disk()
        val p = Process(disk)
        pair(p, mac, key, "Mac")
        pair(p, other, otherKey, "Other")
        grant(p, mac)
        grant(p, other)
        p.queued += mac; p.queued += other
        flushAll(p)
        return disk to p
    }

    private fun assertNothingLeft(p: Process, id: String) {
        assertNull(p.registry.identityKey(id))
        assertFalse(p.registry.hasStoredState(id))
        assertFalse(p.settings.hasDeviceState(id))
        assertNull(p.settings.state.value.deviceFeatures[id])
        assertFalse(p.settings.state.value.phoneAppsMacs.contains(id))
        assertNull("legacy features reference", p.settings.state.value.legacyFeaturesDeviceId?.takeIf { it == id })
        assertNull("direct call reference", p.settings.state.value.directCallDeviceId?.takeIf { it == id })
        assertTrue("no stored value still names the device", p.settingsPrefs.all.values.none { it == id })
        assertTrue(p.settingsPrefs.all.keys.none { it.contains(id) })
        assertTrue(p.trustPrefs.all.keys.none { it.contains(id) })
        assertFalse(p.ledger.isPending(id))
    }

    @Test
    fun normalForgetRemovesPinMetadataGrantsAndTheLedgerEntryOnDisk() {
        val (disk, p) = setup()
        assertEquals(DeviceForget.Result.Completed, p.forget.forget(mac))
        assertNothingLeft(p, mac)
        // What is on disk, not only what this process remembers.
        val restarted = Process(disk)
        assertNothingLeft(restarted, mac)
        assertFalse(mac in restarted.registry.trustedDeviceIds())
        assertTrue(mac !in p.queued)
    }

    @Test
    fun repeatedForgetIsIdempotentAndForgettingAnUnknownDeviceIsSafe() {
        val (_, p) = setup()
        repeat(3) { assertEquals(DeviceForget.Result.Completed, p.forget.forget(mac)) }
        assertEquals(DeviceForget.Result.Completed, p.forget.forget("33333333-3333-4333-8333-333333333333"))
        assertNothingLeft(p, mac)
        assertEquals(otherKey, p.registry.identityKey(other))
    }

    @Test
    fun otherPairedDevicesAreUntouched() {
        val (disk, p) = setup()
        val before = p.trustPrefs.all.filterKeys { it.contains(other) } + p.settingsPrefs.all.filterKeys { it.contains(other) }
        assertEquals(DeviceForget.Result.Completed, p.forget.forget(mac))
        val restarted = Process(disk)
        val after = restarted.trustPrefs.all.filterKeys { it.contains(other) } + restarted.settingsPrefs.all.filterKeys { it.contains(other) }
        assertEquals(before, after)
        assertEquals(otherKey, restarted.registry.identityKey(other))
        assertTrue(restarted.settings.state.value.phoneAppsMacs.contains(other))
        assertTrue(other in p.queued) // the queue is files on disk in production; this one only records the calls
    }

    @Test
    fun aKeyThisVersionDoesNotKnowIsRemovedToo() {
        val (disk, p) = setup()
        // A grant of a feature that no longer exists, and a pin metadata key a later version adds.
        p.settingsPrefs.edit().putBoolean("device.$mac.some_removed_feature", true).commit()
        p.trustPrefs.edit().putString("peer.$mac.futureMetadata", "x").commit()
        assertEquals(DeviceForget.Result.Completed, p.forget.forget(mac))
        val restarted = Process(disk)
        assertTrue(restarted.settingsPrefs.all.keys.none { it.contains(mac) })
        assertTrue(restarted.trustPrefs.all.keys.none { it.contains(mac) })
    }

    @Test
    fun anotherSpellingOfTheSameDeviceIdIsRemoved() {
        val (disk, p) = setup()
        assertEquals(DeviceForget.Result.Completed, p.forget.forget(mac.uppercase()))
        val restarted = Process(disk)
        assertTrue(restarted.trustPrefs.all.keys.none { it.contains(mac, ignoreCase = true) })
        assertTrue(restarted.settingsPrefs.all.keys.none { it.contains(mac, ignoreCase = true) })
    }

    @Test
    fun ifTheRevocationCannotBeRecordedNothingChangesAndTheFailureIsReported() {
        val (disk, p) = setup()
        p.revokedPrefs.failCommit = { true }
        assertEquals(DeviceForget.Result.NotStarted, p.forget.forget(mac))
        val restarted = Process(disk)
        assertEquals(key, restarted.registry.identityKey(mac)) // still paired: Forget was refused, not faked
        assertTrue(restarted.settings.state.value.phoneAppsMacs.contains(mac))
    }

    @Test
    fun aFailedPinDeletionLeavesTheDeviceUntrustedAndTheNextStartFinishesTheJob() {
        val (disk, p) = setup()
        p.trustPrefs.failCommit = { true } // the pin file cannot be written
        val result = p.forget.forget(mac)
        assertEquals(DeviceForget.Result.Pending("pin"), result)
        // This process, and every later one, treats the device as untrusted even though its pin is still on disk.
        assertNull(p.registry.identityKey(mac))
        assertFalse(mac in p.registry.trustedDeviceIds())
        assertEquals(PinWriteResult.Failed, p.registry.replacePin(mac, null, key, "Mac", 1L))
        assertFalse(p.registry.remember(mac, "Mac", key))

        val restarted = Process(disk) // process kill, disk healthy again
        assertNotNull(restarted.trustPrefs.all["peer.$mac.identityKey"]) // the pin file really still holds it
        assertNull(restarted.registry.identityKey(mac))
        assertEquals(mapOf(mac to DeviceForget.Result.Completed), restarted.forget.resumePending())
        assertNothingLeft(restarted, mac)
        assertEquals(otherKey, restarted.registry.identityKey(other))
    }

    @Test
    fun aFailedGrantDeletionIsRetriedAndNeverLeavesAPermissionForTheNextProcess() {
        val (disk, p) = setup()
        p.settingsPrefs.failCommit = { true }
        assertEquals(DeviceForget.Result.Pending("settings"), p.forget.forget(mac))
        // The running process already denies the grants it was asked to revoke.
        assertNull(p.settings.state.value.deviceFeatures[mac])
        assertFalse(p.settings.state.value.phoneAppsMacs.contains(mac))

        val restarted = Process(disk)
        assertTrue(restarted.settingsPrefs.all.keys.any { it.contains(mac) }) // disk still has them...
        assertNull(restarted.registry.identityKey(mac)) // ...but the device is not trusted
        assertEquals(DeviceForget.Result.Completed, restarted.forget.resumePending()[mac])
        assertNothingLeft(restarted, mac)
    }

    @Test
    fun aKillAfterTheRevocationWasRecordedButBeforeAnythingElseWasDeletedDoesNotRestoreTrust() {
        val (disk, p) = setup()
        assertTrue(p.ledger.begin(mac)) // step 1 reached the disk, then the process died
        val restarted = Process(disk)
        assertNull(restarted.registry.identityKey(mac))
        assertTrue(restarted.settingsPrefs.all.keys.any { it.contains(mac) })
        assertEquals(DeviceForget.Result.Completed, restarted.forget.resumePending()[mac])
        assertNothingLeft(restarted, mac)
    }

    @Test
    fun aKillAfterThePinWasDeletedButBeforeTheGrantsWereDoesNotKeepTheGrants() {
        val (disk, p) = setup()
        assertTrue(p.ledger.begin(mac))
        assertTrue(p.registry.forget(mac)) // step 2 reached the disk, then the process died
        val restarted = Process(disk)
        assertNull(restarted.registry.identityKey(mac))
        // A re-pair of the same deviceId must not inherit the old grants: it is refused until the Forget is finished.
        assertEquals(PinWriteResult.Failed, restarted.trust.replacePin(mac, null, key, "Mac", 1L))
        assertEquals(DeviceForget.Result.Completed, restarted.forget.resumePending()[mac])
        assertTrue(restarted.trust.replacePin(mac, null, key, "Mac", 1L) is PinWriteResult.Created)
        assertFalse(restarted.settings.hasDeviceState(mac))
        assertNull(restarted.settings.state.value.deviceFeatures[mac])
    }

    @Test
    fun anAsynchronousApplyLostByAKillIsNotWhatForgetRelaysOn() {
        // The pre-fix code removed the pin with apply(): the removal reached memory only, a kill brought the pin back.
        val (disk, p) = setup()
        p.trustPrefs.edit().remove("peer.$mac.identityKey").apply() // what the old Forget did
        assertNull(p.trust.identityKey(mac))
        assertNotNull(Process(disk).registry.identityKey(mac)) // resurrected after the kill: the defect
        // The fixed Forget survives the same kill.
        assertEquals(DeviceForget.Result.Completed, p.forget.forget(mac))
        assertNull(Process(disk).registry.identityKey(mac))
    }

    @Test
    fun qrReplacementDropsEveryOldMetadataKeyOfTheDevice() {
        val (_, p) = setup()
        p.trustPrefs.edit().putString("peer.$mac.futureMetadata", "stale").commit()
        val replaced = p.trust.replacePin(mac, key, "key-two", "Mac", 5L)
        assertTrue(replaced is PinWriteResult.Replaced)
        assertNull(p.trustPrefs.getString("peer.$mac.futureMetadata", null))
        assertEquals("key-two", p.registry.identityKey(mac))
    }

    // region A-1: only canonical UUID ids are supported; anything else is rejected before anything is deleted

    private fun snapshot(disk: Disk) = Triple(
        LinkedHashMap(disk.trust.values), LinkedHashMap(disk.settings.values), LinkedHashMap(disk.revoked.values),
    )

    @Test
    fun anUnsupportedIdIsRejectedExplicitlyAndNothingIsDeleted() {
        val (disk, p) = setup()
        val before = snapshot(disk)
        listOf(
            "",                         // empty
            " ",                        // blank
            "not-a-uuid",               // malformed
            "X.y",                      // contains a dot
            "$mac.extra",               // a valid UUID followed by an unexpected separator
            "$mac/",                    // unexpected trailing separator
            ".$mac",                    // leading separator
            mac.replace("-", ""),       // no separators: not the canonical form
            "peer.$mac.identityKey",    // a key, not an id
        ).forEach { id ->
            val result = p.forget.forget(id)
            assertEquals("'$id' must be rejected, not Completed", DeviceForget.Result.InvalidDeviceId, result)
        }
        assertEquals("no store was touched", before, snapshot(disk))
        assertEquals(key, Process(disk).registry.identityKey(mac))
        assertTrue("no entry was written (the sentinel is not an entry)", p.revokedPrefs.all.keys.none { it.startsWith("revoked.") })
    }

    @Test
    fun theRegistryAndTheSettingsRefuseAnUnsupportedIdThemselves() {
        val (_, p) = setup()
        assertFalse(p.registry.forget("X.y"))
        assertFalse(p.settings.removeDevice("X.y"))
        assertFalse(p.registry.forget(""))
        assertFalse(p.settings.removeDevice(""))
        assertEquals(key, p.registry.identityKey(mac))
        assertTrue(p.settings.state.value.phoneAppsMacs.contains(mac))
    }

    @Test
    fun aDottedIdOfAnotherStoredDeviceIsNeverTouchedByForgettingAPrefixOfIt() {
        val (disk, p) = setup()
        // A stored entry whose id is not a UUID (it cannot come from QR pairing; planted as legacy data).
        p.trustPrefs.edit().putString("peer.X.y.identityKey", "k").putString("peer.X.y.name", "Odd").commit()
        assertEquals(DeviceForget.Result.Completed, p.forget.forget(mac))
        val restarted = Process(disk)
        assertEquals("the dotted id's keys survive", "k", restarted.trustPrefs.getString("peer.X.y.identityKey", null))
        assertEquals("Odd", restarted.trustPrefs.getString("peer.X.y.name", null))
        // Forgetting the non-UUID id is refused, not faked.
        assertEquals(DeviceForget.Result.InvalidDeviceId, restarted.forget.forget("X.y"))
        assertEquals("k", restarted.trustPrefs.getString("peer.X.y.identityKey", null))
    }

    @Test
    fun aUuidIdWithDottedFutureKeysIsFullyRemoved() {
        val (disk, p) = setup()
        p.trustPrefs.edit().putString("peer.$mac.ble.admission.key", "secret").commit()
        p.settingsPrefs.edit().putBoolean("device.$mac.some.future.flag", true).commit()
        assertEquals(DeviceForget.Result.Completed, p.forget.forget(mac))
        val restarted = Process(disk)
        assertTrue(restarted.trustPrefs.all.keys.none { it.contains(mac) })
        assertTrue(restarted.settingsPrefs.all.keys.none { it.contains(mac) })
    }

    @Test
    fun anUppercaseUuidIsSupported() {
        val (disk, p) = setup()
        assertEquals(DeviceForget.Result.Completed, p.forget.forget(mac.uppercase()))
        assertTrue(Process(disk).trustPrefs.all.keys.none { it.contains(mac, ignoreCase = true) })
    }

    @Test
    fun aGarbageLedgerEntryIsDroppedExplicitlyAtStartAndDoesNotBlockAnything() {
        val (disk, p) = setup()
        p.revokedPrefs.edit().putLong("revoked.X.y", 1L).putLong("revoked.", 2L).commit()
        val restarted = Process(disk)
        val results = restarted.forget.resumePending()
        assertEquals(DeviceForget.Result.InvalidDeviceId, results["X.y"])
        assertEquals(DeviceForget.Result.InvalidDeviceId, results[""])
        assertTrue("only the sentinel remains", restarted.revokedPrefs.all.keys.all { !it.startsWith("revoked.") })
        assertEquals(key, restarted.registry.identityKey(mac)) // no real device was affected
    }

    // endregion

    @Test
    fun theLedgerHoldsNoSecretOrPermission() {
        val (disk, p) = setup()
        p.ledger.begin(mac)
        val entries = DurablePreferences(disk.revoked).all
        assertEquals(setOf("revoked.$mac", "ledger.sentinel"), entries.keys)   // the sentinel is a constant marker (C2.3 L4), not a secret
        assertEquals("v1", entries["ledger.sentinel"])
        assertTrue(entries.filterKeys { it.startsWith("revoked.") }.values.all { it is Long })
    }
}

/** A SharedPreferences whose memory and disk are separate: `apply()` is memory only, `commit()` flushes. */
internal class DurablePreferences(private val disk: Disk) : SharedPreferences {
    class Disk { val values = linkedMapOf<String, Any?>() }

    private val memory = LinkedHashMap(disk.values)
    /** Return true to make the n-th commit fail (nothing is written). */
    var failCommit: (Int) -> Boolean = { false }
    private var commits = 0

    fun flush() { disk.values.clear(); disk.values.putAll(memory) }

    /** Setup commits (pins written by a test fixture) do not count toward [failCommit]'s n. */
    fun resetCommitCount() { commits = 0 }

    override fun getAll(): MutableMap<String, *> = LinkedHashMap(memory)
    override fun getString(key: String, defValue: String?) = memory[key] as? String ?: defValue
    @Suppress("UNCHECKED_CAST")
    override fun getStringSet(key: String, defValues: MutableSet<String>?) = (memory[key] as? Set<String>)?.toMutableSet() ?: defValues
    override fun getInt(key: String, defValue: Int) = memory[key] as? Int ?: defValue
    override fun getLong(key: String, defValue: Long) = memory[key] as? Long ?: defValue
    override fun getFloat(key: String, defValue: Float) = memory[key] as? Float ?: defValue
    override fun getBoolean(key: String, defValue: Boolean) = memory[key] as? Boolean ?: defValue
    override fun contains(key: String) = memory.containsKey(key)
    override fun registerOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit
    override fun unregisterOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit

    override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
        private val changes = linkedMapOf<String, Any?>()
        private val removals = mutableSetOf<String>()
        private var clear = false
        override fun putString(key: String, value: String?) = apply { changes[key] = value }
        override fun putStringSet(key: String, values: MutableSet<String>?) = apply { changes[key] = values?.toSet() }
        override fun putInt(key: String, value: Int) = apply { changes[key] = value }
        override fun putLong(key: String, value: Long) = apply { changes[key] = value }
        override fun putFloat(key: String, value: Float) = apply { changes[key] = value }
        override fun putBoolean(key: String, value: Boolean) = apply { changes[key] = value }
        override fun remove(key: String) = apply { removals += key }
        override fun clear() = apply { clear = true }
        private fun applyToMemory() {
            if (clear) memory.clear()
            removals.forEach(memory::remove)
            changes.forEach { (key, value) -> if (value == null) memory.remove(key) else memory[key] = value }
        }
        override fun commit(): Boolean {
            commits++
            if (failCommit(commits)) return false
            applyToMemory()
            flush()
            return true
        }
        override fun apply() = applyToMemory() // reaches memory only: lost if the process dies before something flushes
    }
}
