package dev.telun.android

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class HotspotAnnounceTest {
    @Test
    fun onlyAnInterfaceThatIsNoNetworkCountsAsTheHotspot() {
        val interfaces = mapOf(
            "wlan0" to listOf("192.168.0.72"),
            "swlan0" to listOf("10.211.63.10"),
            "rmnet_data0" to listOf("10.164.231.15"),
            "lo" to listOf("127.0.0.1"),
        )
        assertEquals(listOf("10.211.63.10"), HotspotAnnounce.addresses(interfaces, setOf("wlan0", "rmnet_data0")))
        assertEquals(emptyList<String>(), HotspotAnnounce.addresses(interfaces - "swlan0", setOf("wlan0", "rmnet_data0")))
    }

    @Test
    fun publicAndMalformedAddressesAreNeverAnnounced() {
        assertTrue(HotspotAnnounce.isPrivateIpv4("172.20.1.1"))
        assertFalse(HotspotAnnounce.isPrivateIpv4("172.32.1.1"))
        assertFalse(HotspotAnnounce.isPrivateIpv4("8.8.8.8"))
        assertFalse(HotspotAnnounce.isPrivateIpv4("10.0.0"))
        assertFalse(HotspotAnnounce.isPrivateIpv4("10.0.0.256"))
        val many = mapOf("ap0" to (1..9).map { "192.168.43.$it" })
        assertEquals(HotspotAnnounce.MAX_ADDRESSES, HotspotAnnounce.addresses(many, emptySet()).size)
    }

    @Test
    fun thePayloadListsTheAddresses() {
        val json = JSONObject(String(HotspotAnnounce.payload(listOf("10.211.63.10"))))
        assertEquals("10.211.63.10", json.getJSONArray("addresses").getString(0))
        assertEquals(0, JSONObject(String(HotspotAnnounce.payload(emptyList()))).getJSONArray("addresses").length())
    }
}
