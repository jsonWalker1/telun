package dev.telun.android

import org.json.JSONArray
import org.json.JSONObject

/**
 * HOTSPOT (hardware 2026-12-25): Android does not advertise the service into this phone's own hotspot, so a Mac that joins
 * it never discovers the phone. Over the authenticated BLE link the phone tells its Macs its hotspot addresses (`net.hotspot`,
 * phone to Mac only); the Mac dials one only while it is itself in that subnet. Pure parts here (tested).
 */
internal object HotspotAnnounce {
    const val KIND = "net.hotspot"
    const val MAX_ADDRESSES = 4

    /**
     * The private IPv4 addresses of interfaces that are up and not in [networkInterfaces], the interfaces of Wi-Fi, mobile
     * data and VPN networks (the caller leaves out a local network: Android 15+ registers the hotspot as one). Sorted, so an
     * unchanged hotspot is not resent.
     */
    fun addresses(interfaces: Map<String, List<String>>, networkInterfaces: Set<String>): List<String> =
        interfaces.filterKeys { it !in networkInterfaces && it != "lo" }.values.flatten()
            .filter(::isPrivateIpv4).distinct().sorted().take(MAX_ADDRESSES)

    /** `{"addresses":[…]}`; an empty list says the hotspot is off. */
    fun payload(addresses: List<String>): ByteArray =
        JSONObject().put("addresses", JSONArray(addresses)).toString().toByteArray(Charsets.UTF_8)

    fun isPrivateIpv4(address: String): Boolean {
        val octets = address.split('.').map { it.toIntOrNull() ?: return false }
        if (octets.size != 4 || octets.any { it !in 0..255 }) return false
        return octets[0] == 10 || (octets[0] == 172 && octets[1] in 16..31) || (octets[0] == 192 && octets[1] == 168)
    }
}
