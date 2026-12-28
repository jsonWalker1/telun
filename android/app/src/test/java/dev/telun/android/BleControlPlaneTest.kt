package dev.telun.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** BLE CONTROL PLANE: link-only eligibility, remembered capabilities, clipboard BLE form and dedup. */
class BleControlPlaneTest {
    private val mac = "ff185f1a-0000-4000-8000-000000000002"

    @Test fun aLinkAloneIsUsedOnlyWithoutASessionWithALinkTheFeatureAndTheGrant() {
        assertTrue(linkOffered(sessionUp = false, linkReady = true, peerTookFeature = true, locallyAllowed = true))
        assertFalse("a session decides", linkOffered(sessionUp = true, linkReady = true, peerTookFeature = true, locallyAllowed = true))
        assertFalse("no link", linkOffered(sessionUp = false, linkReady = false, peerTookFeature = true, locallyAllowed = true))
        assertFalse("peer never took it", linkOffered(sessionUp = false, linkReady = true, peerTookFeature = false, locallyAllowed = true))
        assertFalse("grant revoked", linkOffered(sessionUp = false, linkReady = true, peerTookFeature = true, locallyAllowed = false))
    }

    @Test fun capabilitiesOfTheLastSessionAreRememberedReplacedAndForgotten() {
        val caps = LinkCapabilities()
        assertFalse(caps.has(mac, "clipboard"))
        caps.record(mac, mapOf("clipboard" to true, "battery" to false))
        assertTrue(caps.has(mac, "clipboard"))
        assertFalse(caps.has(mac, "battery"))
        caps.record(mac, mapOf("clipboard" to false)) // the next session turned it off
        assertFalse(caps.has(mac, "clipboard"))
        caps.record(mac, mapOf("clipboard" to true))
        caps.forget(mac)
        assertFalse("Forget", caps.has(mac, "clipboard"))
    }

    private class MemoryStorage : LinkCapabilityStorage {
        val records = mutableMapOf<String, String>()
        override fun loadLinkCapabilities() = records.toMap()
        override fun saveLinkCapabilities(deviceId: String, encoded: String) { records[deviceId] = encoded }
        override fun removeLinkCapabilities(deviceId: String) { records.remove(deviceId) }
    }

    @Test fun capabilitiesOfTheFirstSessionSurviveARestart() {
        val storage = MemoryStorage()
        LinkCapabilities(storage, setOf(mac)).record(mac, mapOf("notifications" to true, "battery" to true, "files" to false))
        val restarted = LinkCapabilities(storage, setOf(mac)) // app restart, BLE-only: no session yet
        assertTrue(restarted.has(mac, "notifications"))
        assertTrue(restarted.has(mac, "battery"))
        assertFalse(restarted.has(mac, "files"))
        assertTrue(linkOffered(sessionUp = false, linkReady = true, peerTookFeature = restarted.has(mac, "battery"), locallyAllowed = true))
    }

    @Test fun aLaterSessionUpdatesThePersistedCapabilities() {
        val storage = MemoryStorage()
        val caps = LinkCapabilities(storage, setOf(mac))
        caps.record(mac, mapOf("notifications" to true))
        caps.record(mac, mapOf("notifications" to false)) // turned off on the Mac, seen over TCP
        assertFalse(LinkCapabilities(storage, setOf(mac)).has(mac, "notifications"))
    }

    @Test fun forgetRemovesThePersistedCapabilities() {
        val storage = MemoryStorage()
        val caps = LinkCapabilities(storage, setOf(mac))
        caps.record(mac, mapOf("clipboard" to true))
        caps.forget(mac)
        assertTrue(storage.records.isEmpty())
        assertNull(LinkCapabilities(storage, setOf(mac)).of(mac))
    }

    @Test fun aLateFeatureUpdateOfAnEndedSessionDoesNotOutliveAReplacementReset() {
        val storage = MemoryStorage()
        val caps = LinkCapabilities(storage, setOf(mac))
        var oldSessionRegistered = true
        caps.recordIf(mac, mapOf("clipboard" to true)) { oldSessionRegistered }
        oldSessionRegistered = false // QR replacement: the old session ends ...
        caps.forget(mac) // ... then resetDeviceState
        caps.recordIf(mac, mapOf("clipboard" to true, "notifications" to true)) { oldSessionRegistered } // late, old session
        assertNull(caps.of(mac))
        assertTrue(storage.records.isEmpty())
        caps.recordIf(mac, mapOf("notifications" to true)) { true } // the new identity's own session
        assertTrue(LinkCapabilities(storage, setOf(mac)).has(mac, "notifications"))
    }

    @Test fun capabilitiesOfADeviceThatIsNoLongerTrustedAreDroppedAtLoad() {
        val storage = MemoryStorage()
        LinkCapabilities(storage, setOf(mac)).record(mac, mapOf("clipboard" to true))
        val other = "aaaaaaaa-0000-4000-8000-000000000003"
        val loaded = LinkCapabilities(storage, setOf(other)) // trust gone outside Forget (e.g. restored data)
        assertFalse(loaded.has(mac, "clipboard"))
        assertTrue("pruned from storage", storage.records.isEmpty())
        assertFalse("never seen", loaded.has(other, "clipboard"))
    }

    @Test fun anUnreadableRecordIsUnknownNotOffered() {
        val storage = MemoryStorage()
        storage.records[mac] = "not json"
        assertNull(LinkCapabilities(storage, setOf(mac)).of(mac))
        assertTrue(storage.records.isEmpty())
        assertNull(decodeLinkCapabilities("""{"v":2,"features":{"clipboard":true}}"""))
        assertNull(decodeLinkCapabilities("""{"v":1,"features":{"clipboard":"yes"}}"""))
        assertEquals(mapOf("clipboard" to true), decodeLinkCapabilities(encodeLinkCapabilities(mapOf("clipboard" to true))))
    }

    @Test fun theBluetoothNotePromisesFeaturesOnlyOnceTheyAreKnown() {
        assertTrue(bluetoothOnlyNote("Mac", capabilitiesKnown = true).contains("work"))
        assertFalse(bluetoothOnlyNote("Mac", capabilitiesKnown = false).contains(" work"))
        assertTrue(bluetoothOnlyNote("Mac", capabilitiesKnown = false).contains("once"))
    }

    @Test fun theClipboardBleFormCarriesTheMessageIdAndRoundTrips() {
        val ble = bleClipboardPlaintext("id-1", "Ahoj 😀".toByteArray())!!
        val (id, body) = parseBleClipboard(ble)!!
        assertEquals("id-1", id)
        assertEquals("Ahoj 😀", String(body, Charsets.UTF_8))
        val ack = parseBleClipboard(bleClipboardPlaintext("id-2", ByteArray(0))!!)!!
        assertEquals("id-2", ack.first)
        assertEquals(0, ack.second.size)
    }

    @Test fun clipboardThatDoesNotFitOneBleMessageIsNotSentOverBle() {
        assertNull(bleClipboardPlaintext("id", ByteArray(BleWire.MAX_MESSAGE_PLAINTEXT) { 'a'.code.toByte() }))
        assertTrue(bleClipboardPlaintext("id", ByteArray(7_000) { 'a'.code.toByte() })!!.size <= BleWire.MAX_MESSAGE_PLAINTEXT)
        assertNull("no id", bleClipboardPlaintext("", ByteArray(1)))
        assertNull(parseBleClipboard("not json".toByteArray()))
        assertNull(parseBleClipboard("""{"body":"x"}""".toByteArray()))
    }

    @Test fun aRetriedClipboardIsAppliedOnceAndIdsArePerSenderAndBounded() {
        val ids = RecentLinkMessageIds(limit = 2)
        assertTrue(ids.accept(mac, "a"))
        assertFalse("the retry", ids.accept(mac, "a"))
        assertTrue("another sender", ids.accept("other", "a"))
        assertTrue(ids.accept(mac, "b"))
        assertTrue(ids.accept(mac, "c"))
        assertTrue("evicted beyond the bound", ids.accept(mac, "a"))
        ids.forget(mac)
        assertTrue(ids.accept(mac, "b"))
    }

    // PROD-36: features.link

    private fun featuresJson(values: Map<String, Any?>, version: Int = 1): ByteArray =
        org.json.JSONObject().put("version", version)
            .put("features", org.json.JSONObject().apply { values.forEach { (k, v) -> if (v != null) put(k, v) } })
            .toString().toByteArray()

    private val allOn: Map<String, Any?> get() = TelunFeature.entries.associate { it.key to true }

    @Test fun aFullLinkFeatureStateIsTakenAsIs() {
        val capabilities = parseLinkFeatureState(featuresJson(allOn + (TelunFeature.FILES.key to false))) { featureEnabledByLegacyPeer(it) }
        assertEquals(false, capabilities?.get(TelunFeature.FILES.key))
        assertEquals(true, capabilities?.get(TelunFeature.NOTIFICATIONS.key))
        assertEquals(TelunFeature.entries.size + 1, capabilities?.size) // + clipboard_sensitive (false: this Mac did not say it)
        assertEquals(false, capabilities?.get(ClipboardSensitivity.MAC_CAPABILITY))
    }

    @Test fun aFeatureALegacyPeerMayOmitCountsAsOffAnyOtherMissingOneIsInvalid() {
        val omittable = TelunFeature.entries.first { !featureEnabledByLegacyPeer(it) }
        val noOptional = parseLinkFeatureState(featuresJson(allOn - omittable.key)) { featureEnabledByLegacyPeer(it) }
        assertEquals(false, noOptional?.get(omittable.key))
        assertNull(parseLinkFeatureState(featuresJson(allOn - TelunFeature.NOTIFICATIONS.key)) { featureEnabledByLegacyPeer(it) })
    }

    @Test fun aWrongVersionOrANonBooleanIsInvalid() {
        assertNull(parseLinkFeatureState(featuresJson(allOn, version = 2)) { featureEnabledByLegacyPeer(it) })
        assertNull(parseLinkFeatureState(featuresJson(allOn + (TelunFeature.FILES.key to 1))) { featureEnabledByLegacyPeer(it) })
        assertNull(parseLinkFeatureState("not json".toByteArray()) { featureEnabledByLegacyPeer(it) })
    }
}
