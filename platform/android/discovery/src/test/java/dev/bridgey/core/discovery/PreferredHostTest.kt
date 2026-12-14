package dev.bridgey.core.discovery

import java.net.InetAddress
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Hardware 2026-12-14: a resolve listed a link-local IPv6 first; it cannot be dialled without its interface. */
class PreferredHostTest {
    private fun ip(literal: String) = InetAddress.getByName(literal)

    @Test
    fun ipv4ComesFirstThenARoutableIpv6AndALinkLocalLast() {
        val linkLocal = ip("fe80::1c16:320:383e:e99a")
        val global = ip("2a02:8308:6092:1c00::9570")
        val v4 = ip("192.168.0.16")
        assertEquals(v4, NsdDiscoveryService.preferredHost(listOf(linkLocal, global, v4)))
        assertEquals(global, NsdDiscoveryService.preferredHost(listOf(linkLocal, global)))
        assertEquals("a link-local address is still better than none", linkLocal, NsdDiscoveryService.preferredHost(listOf(linkLocal)))
        assertNull(NsdDiscoveryService.preferredHost(emptyList()))
    }
}
