package dev.bridgey.core.tlstransport

import java.time.ZoneOffset
import java.time.ZonedDateTime

/** A minimal DER writer: just enough ASN.1 to build one self-signed certificate. */
internal object Der {
    fun tlv(tag: Int, body: ByteArray): ByteArray {
        val n = body.size
        val length = when { n < 0x80 -> byteArrayOf(n.toByte()); n <= 0xFF -> byteArrayOf(0x81.toByte(), n.toByte()); n <= 0xFFFF -> byteArrayOf(0x82.toByte(), (n shr 8).toByte(), n.toByte())
            else -> byteArrayOf(0x83.toByte(), (n shr 16).toByte(), (n shr 8).toByte(), n.toByte()) }
        return byteArrayOf(tag.toByte()) + length + body
    }
    fun sequence(vararg parts: ByteArray) = tlv(0x30, parts.fold(ByteArray(0)) { a, b -> a + b })
    fun set(vararg parts: ByteArray) = tlv(0x31, parts.fold(ByteArray(0)) { a, b -> a + b })
    fun integer(value: Int) = tlv(0x02, byteArrayOf(value.toByte()))
    /** `bytes` is a big-endian magnitude; a leading zero byte is added when the top bit is set so the number stays positive. */
    fun integer(bytes: ByteArray): ByteArray {
        var b = bytes.dropWhile { it.toInt() == 0 }.toByteArray(); if (b.isEmpty()) b = byteArrayOf(0)
        if (b[0].toInt() and 0x80 != 0) b = byteArrayOf(0) + b
        return tlv(0x02, b)
    }
    fun oid(vararg bytes: Int) = tlv(0x06, ByteArray(bytes.size) { bytes[it].toByte() })
    fun utf8String(s: String) = tlv(0x0C, s.toByteArray())
    fun bitString(d: ByteArray) = tlv(0x03, byteArrayOf(0) + d)
    fun contextExplicit(n: Int, body: ByteArray) = tlv(0xA0 or n, body)
    /** UTCTime until 2049, GeneralizedTime from 2050 (RFC 5280). */
    fun time(epochMillis: Long): ByteArray {
        val t = ZonedDateTime.ofInstant(java.time.Instant.ofEpochMilli(epochMillis), ZoneOffset.UTC)
        val rest = "%02d%02d%02d%02d%02dZ".format(t.monthValue, t.dayOfMonth, t.hour, t.minute, t.second)
        return if (t.year < 2050) tlv(0x17, ("%02d".format(t.year % 100) + rest).toByteArray()) else tlv(0x18, ("%04d".format(t.year) + rest).toByteArray())
    }
}
