package dev.bridgey.android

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
}
