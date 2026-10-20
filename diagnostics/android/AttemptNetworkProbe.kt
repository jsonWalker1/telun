package dev.bridgey.android

import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import java.security.MessageDigest

// R3a ATTEMPT JOURNAL - NETWORK FACTS (Android)
//
// Read-only facts about the networks a reconnect attempt could use. Nothing here binds a socket,
// changes routing or triggers a lookup: hosts are classified by their literal text only. Exported
// values are categories ("wifi", "ipv4_private", "yes"), never addresses.

/** The kind of an endpoint literal, without resolving it. */
internal fun classifyEndpoint(host: String?): String {
    if (host.isNullOrBlank()) return "unknown"
    ipv4ToInt(host)?.let { ip ->
        val a = ip ushr 24 and 0xff
        val b = ip ushr 16 and 0xff
        return when {
            a == 10 || (a == 172 && b in 16..31) || (a == 192 && b == 168) -> "ipv4_private"
            a == 169 && b == 254 -> "ipv4_link_local"
            a == 100 && b in 64..127 -> "ipv4_cgnat"
            else -> "ipv4_other"
        }
    }
    if (':' in host) {
        val lower = host.lowercase()
        return when {
            lower.startsWith("fe80") -> "ipv6_link_local"
            lower.startsWith("fc") || lower.startsWith("fd") -> "ipv6_ula"
            else -> "ipv6_other"
        }
    }
    return "hostname"
}

internal fun ipv4ToInt(value: String): Int? {
    val parts = value.split('.')
    if (parts.size != 4) return null
    var result = 0
    for (part in parts) {
        val octet = part.toIntOrNull()?.takeIf { it in 0..255 && part.length in 1..3 } ?: return null
        result = (result shl 8) or octet
    }
    return result
}

internal fun ipv4InSubnet(address: String, network: String, prefixLength: Int): Boolean? {
    val a = ipv4ToInt(address) ?: return null
    val n = ipv4ToInt(network) ?: return null
    if (prefixLength !in 0..32) return null
    val mask = if (prefixLength == 0) 0 else -1 shl (32 - prefixLength)
    return (a and mask) == (n and mask)
}

/**
 * The local address libcore reports in a failed connect ("failed to connect to /X (port P) from
 * /Y (port Q) after N ms"). Only an address literal is accepted; anything else is null (unknown).
 */
internal fun localAddressFromConnectError(message: String?): String? {
    val match = Regex("""from /([0-9A-Fa-f:.%a-z]+) \(port""").find(message ?: return null) ?: return null
    val literal = match.groupValues[1].substringBefore('%')
    return literal.takeIf { ipv4ToInt(it) != null || ':' in it }
}

/** One network the device has, by type, with its own addresses (address literal, prefix length). */
internal data class NetworkFacts(val type: String, val addresses: List<Pair<String, Int>>)

/**
 * An address literal in one comparable form: the IPv6 scope ("%wlan0") is dropped and IPv6 is
 * canonicalised (APIs differ in how they compress it). Only literals are parsed - a non-literal
 * returns null, so nothing here can trigger a DNS lookup. Never exported.
 */
internal fun normalizeAddressLiteral(value: String?): String? {
    val literal = value?.trim()?.substringBefore('%')?.lowercase()?.takeIf { it.isNotEmpty() } ?: return null
    if (ipv4ToInt(literal) != null) return literal
    if (':' !in literal || !Regex("^[0-9a-f:.]+$").matches(literal)) return null
    return runCatching { java.net.InetAddress.getByName(literal).hostAddress?.substringBefore('%')?.lowercase() }.getOrNull()
}

/**
 * The network a local address belongs to. Exact address match only (after normalising scope and
 * IPv6 notation); several matching networks of different types, or none, is "unknown" - the route
 * is never guessed from the default network.
 */
internal fun routeForLocalAddress(local: String?, networks: List<NetworkFacts>): String {
    val address = normalizeAddressLiteral(local) ?: return "unknown"
    val types = networks.filter { n -> n.addresses.any { normalizeAddressLiteral(it.first) == address } }
        .map { it.type }.toSet()
    return types.singleOrNull() ?: "unknown"
}

/** Whether an IPv4 endpoint lies in one of the Wi-Fi network's own subnets: yes / no / unknown. */
internal fun endpointOnSubnet(host: String?, network: NetworkFacts?): String {
    if (host == null || network == null || ipv4ToInt(host) == null) return "unknown"
    val ipv4 = network.addresses.filter { ipv4ToInt(it.first) != null }
    if (ipv4.isEmpty()) return "unknown"
    return if (ipv4.any { ipv4InSubnet(host, it.first, it.second) == true }) "yes" else "no"
}

/** A pseudonym of a session id: the same on both peers (they share the id), never the id itself. */
internal fun sessionPseudonym(sessionId: String?): String? {
    if (sessionId.isNullOrEmpty()) return null
    val digest = MessageDigest.getInstance("SHA-256").digest(sessionId.toByteArray(Charsets.UTF_8))
    return digest.take(4).joinToString("") { "%02x".format(it) }
}

internal data class AttemptNetwork(val defaultNetwork: String, val wifiAvailable: String, val endpointOnWifiSubnet: String)

internal data class AttemptRoute(val type: String, val evidence: String)

/** Reads the device's networks through ConnectivityManager. Never throws; failures read "unknown". */
internal class AndroidNetworkProbe(private val connectivity: ConnectivityManager?) {
    @Suppress("DEPRECATION")
    fun networks(): List<NetworkFacts> = runCatching {
        val cm = connectivity ?: return emptyList()
        cm.allNetworks.mapNotNull { network ->
            val type = typeOf(cm.getNetworkCapabilities(network)) ?: return@mapNotNull null
            val addresses = cm.getLinkProperties(network)?.linkAddresses.orEmpty()
                .mapNotNull { link -> link.address?.hostAddress?.let { it to link.prefixLength } }
            NetworkFacts(type, addresses)
        }
    }.getOrDefault(emptyList())

    fun defaultNetwork(): String = runCatching {
        val cm = connectivity ?: return "unknown"
        val network = cm.activeNetwork ?: return "none"
        typeOf(cm.getNetworkCapabilities(network)) ?: "unknown"
    }.getOrDefault("unknown")

    fun snapshot(host: String?): AttemptNetwork {
        val networks = networks()
        val wifi = networks.firstOrNull { it.type == "wifi" }
        return AttemptNetwork(
            defaultNetwork = defaultNetwork(),
            wifiAvailable = if (connectivity == null) "unknown" else if (wifi != null) "yes" else "no",
            endpointOnWifiSubnet = endpointOnSubnet(host, wifi),
        )
    }

    fun route(localAddress: String?, evidence: String): AttemptRoute =
        AttemptRoute(routeForLocalAddress(localAddress, networks()), if (localAddress == null) "none" else evidence)

    private fun typeOf(capabilities: NetworkCapabilities?): String? = when {
        capabilities == null -> null
        capabilities.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> "vpn"
        capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
        capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
        capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
        else -> "other"
    }
}
