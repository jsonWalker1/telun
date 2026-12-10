package dev.bridgey.core.tlsauth

/** An IPv4 (4 bytes) or IPv6 (16 bytes) address. Used only to group connections for limiting: an address is never an identity. */
class RemoteAddress private constructor(internal val octets: List<Byte>) {
    val isIpv6: Boolean get() = octets.size == 16
    override fun equals(other: Any?) = other is RemoteAddress && other.octets == octets
    override fun hashCode() = octets.hashCode()
    override fun toString() = octets.joinToString(".") { (it.toInt() and 0xFF).toString() }

    companion object {
        fun of(bytes: ByteArray): RemoteAddress {
            require(bytes.size == 4 || bytes.size == 16) { "an address has 4 or 16 bytes" }
            return RemoteAddress(bytes.toList())
        }
    }
}

data class Endpoint(val address: RemoteAddress, val port: Int)

/**
 * The key under which a source is accounted. IPv4: the full address. IPv6: the full address for a source that completed tls.auth in this
 * run, the /64 prefix otherwise.
 */
internal data class SourceKey(val bytes: List<Byte>, val isPrefix: Boolean) {
    companion object {
        fun make(address: RemoteAddress, known: KnownSources): SourceKey =
            if (address.isIpv6 && !known.isKnown(address)) SourceKey(address.octets.take(8), true) else SourceKey(address.octets, false)
    }
}
