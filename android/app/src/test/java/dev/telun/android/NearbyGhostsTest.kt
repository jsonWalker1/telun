package dev.telun.android

import dev.telun.core.discovery.DiscoveredPeer
import org.junit.Assert.assertEquals
import org.junit.Test

class NearbyGhostsTest {
    private fun peer(service: String, id: String?, host: String? = "192.168.0.221", port: Int? = 42_458, seen: Long = 0) =
        DiscoveredPeer(service, id, "Mac", "macos", 1, host, port, seenAtMillis = seen)

    @Test
    fun oldRegistrationsOfAPairedMacAreNotNewDevices() {
        val live = peer("Telun-live", "live", seen = 100)
        val ghostA = peer("Telun-ghostA", "ghostA", seen = 10)
        val ghostB = peer("Telun-ghostB", "ghostB", seen = 20)
        assertEquals(emptyList<DiscoveredPeer>(), nearbyWithoutGhosts(listOf(live, ghostA, ghostB), setOf("live")))
    }

    @Test
    fun severalUnpairedAdvertsOfOneEndpointShowTheNewestOnce() {
        val old = peer("Telun-old", "old", seen = 10)
        val newest = peer("Telun-new", "new", seen = 90)
        assertEquals(listOf(newest), nearbyWithoutGhosts(listOf(old, newest), emptySet()))
    }

    @Test
    fun differentDevicesStayAndUnresolvedAdvertsAreKept() {
        val a = peer("Telun-a", "a", host = "192.168.0.10")
        val b = peer("Telun-b", "b", host = "192.168.0.11")
        val unresolved = peer("Telun-c", "c", host = null, port = null)
        assertEquals(listOf(a, b, unresolved), nearbyWithoutGhosts(listOf(a, b, unresolved), emptySet()))
    }

    @Test
    fun aPairedDeviceItselfIsNeverListed() {
        val live = peer("Telun-live", "live")
        assertEquals(emptyList<DiscoveredPeer>(), nearbyWithoutGhosts(listOf(live), setOf("live")))
    }
}
