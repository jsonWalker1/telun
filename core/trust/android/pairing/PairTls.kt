package dev.telun.android

import java.security.MessageDigest
import java.util.Base64
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec
import org.json.JSONObject

/**
 * TLS STEP 4: QR pairing over TLS 1.3 (`pair-v1`, docs/architecture/security/tls13/pairing-tls.md), the same pure part as the Mac's
 * PairTls.swift: keys, binder, transcript, signed contexts, check code, the accept/done MACs and the message codec. No network, no trust
 * store. protocol/test-vectors/tls13/pair-v1.json pins every byte.
 */
internal object PairTls {
    const val ALPN = "telun-pair/1"
    const val EXPORTER_LABEL = "EXPORTER-telun-pair-v1"
    const val MAX_LINE_BYTES = 4096

    /** What both ends of one pairing connection know: the QR secret and id, the nonce, both identities and both TLS leaves. */
    class Inputs(
        val ps: ByteArray, val pid: ByteArray, val nonce: ByteArray, val exporter: ByteArray,
        val offererId: String, val scannerId: String,
        val offererIdentityKey: ByteArray, val scannerIdentityKey: ByteArray,
        val offererLeaf: ByteArray, val scannerLeaf: ByteArray,
    )

    fun l(d: ByteArray): ByteArray = byteArrayOf((d.size ushr 24).toByte(), (d.size ushr 16).toByte(), (d.size ushr 8).toByte(), d.size.toByte()) + d
    fun l(s: String): ByteArray = l(s.toByteArray(Charsets.UTF_8))
    fun h(d: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(d)

    fun mac(key: ByteArray, data: ByteArray): ByteArray = Mac.getInstance("HmacSHA256").run { init(SecretKeySpec(key, "HmacSHA256")); doFinal(data) }

    /** RFC 5869 with SHA-256, 32 bytes (one block). */
    fun hkdf(ikm: ByteArray, salt: ByteArray, info: String): ByteArray {
        val prk = mac(salt, ikm)
        return mac(prk, info.toByteArray(Charsets.UTF_8) + byteArrayOf(1))
    }

    fun bindKey(ps: ByteArray, pid: ByteArray): ByteArray = hkdf(ps, pid, "telun-pair-v1 binder")
    fun doneKey(ps: ByteArray, exporter: ByteArray): ByteArray = hkdf(ps, exporter, "telun-pair-v1 done")

    /** The binder covers the scanner identity, pid, nonce, both leaves and the exporter (not the offerer identity: it is sent later). */
    fun binder(i: Inputs): ByteArray = mac(
        bindKey(i.ps, i.pid),
        l("telun-pair-v1 bind") + l(i.pid) + l(i.nonce) + l(i.scannerId) + l(h(i.scannerIdentityKey)) + l(h(i.scannerLeaf)) + l(h(i.offererLeaf)) + l(i.exporter),
    )

    fun transcript(i: Inputs, binder: ByteArray): ByteArray =
        l(i.pid) + l(i.nonce) + l(binder) + l(i.offererId) + l(i.scannerId) + l(h(i.offererIdentityKey)) + l(h(i.scannerIdentityKey)) +
            l(h(i.offererLeaf)) + l(h(i.scannerLeaf)) + l(i.exporter)

    enum class Role(val wire: String) { OFFERER("offerer"), SCANNER("scanner") }
    fun context(role: Role, transcript: ByteArray): ByteArray = l("telun-pair-v1") + l(role.wire) + transcript

    fun code(doneKey: ByteArray, transcript: ByteArray): String {
        val m = mac(doneKey, l("code") + transcript)
        val value = ((m[0].toLong() and 0xFF) shl 24 or ((m[1].toLong() and 0xFF) shl 16) or ((m[2].toLong() and 0xFF) shl 8) or (m[3].toLong() and 0xFF)) % 1_000_000
        return "%06d".format(value)
    }
    fun offererMac(doneKey: ByteArray, transcript: ByteArray): ByteArray = mac(doneKey, l("offerer accept") + transcript)
    fun scannerMac(doneKey: ByteArray, transcript: ByteArray): ByteArray = mac(doneKey, l("scanner done") + transcript)

    fun equal(a: ByteArray, b: ByteArray): Boolean = MessageDigest.isEqual(a, b)
    fun verify(publicKey: ByteArray, message: ByteArray, signature: ByteArray): Boolean = QrPairingV1.verifySignature(publicKey, message, signature)
    fun isValidPoint(key: ByteArray): Boolean = key.size == 65 && QrPairingV1.publicKey(key) != null

    // region messages (one JSON object per line)

    sealed interface Message {
        class Bind(val pid: ByteArray, val nonce: ByteArray, val scannerId: String, val scannerKey: ByteArray, val scannerName: String,
                   val platform: String, val binder: ByteArray) : Message
        class Offerer(val offererId: String, val offererKey: ByteArray, val offererName: String, val signature: ByteArray) : Message
        class Scanner(val signature: ByteArray) : Message
        class Accept(val mac: ByteArray) : Message
        class Done(val mac: ByteArray) : Message
        class Reject(val reason: String) : Message
    }

    private fun b64(d: ByteArray): String = Base64.getEncoder().encodeToString(d)

    fun encode(message: Message): ByteArray {
        val o = JSONObject().put("v", 1)
        when (message) {
            is Message.Bind -> o.put("kind", "pair.bind").put("pid", b64(message.pid)).put("nonce", b64(message.nonce)).put("idS", message.scannerId)
                .put("ikS", b64(message.scannerKey)).put("nameS", message.scannerName).put("platform", message.platform).put("binder", b64(message.binder))
            is Message.Offerer -> o.put("kind", "pair.offerer").put("idO", message.offererId).put("ikO", b64(message.offererKey))
                .put("nameO", message.offererName).put("sig", b64(message.signature))
            is Message.Scanner -> o.put("kind", "pair.scanner").put("sig", b64(message.signature))
            is Message.Accept -> o.put("kind", "pair.accept").put("mac", b64(message.mac))
            is Message.Done -> o.put("kind", "pair.done").put("mac", b64(message.mac))
            is Message.Reject -> o.put("kind", "pair.reject").put("reason", message.reason)
        }
        return (o.toString() + "\n").toByteArray(Charsets.UTF_8)
    }

    /** One line without its newline; null for anything malformed, oversized or of another version. */
    fun decode(line: ByteArray): Message? {
        if (line.size > MAX_LINE_BYTES) return null
        val o = runCatching { JSONObject(String(line, Charsets.UTF_8)) }.getOrNull() ?: return null
        if (o.optInt("v", -1) != 1) return null
        fun bin(k: String, n: Int? = null): ByteArray? {
            val s = o.optString(k).takeIf { it.isNotEmpty() } ?: return null
            val d = runCatching { Base64.getDecoder().decode(s) }.getOrNull() ?: return null
            return d.takeIf { n == null || it.size == n }
        }
        fun text(k: String, max: Int = 64): String? = o.optString(k).takeIf { it.isNotEmpty() && it.toByteArray(Charsets.UTF_8).size <= max }
        return when (o.optString("kind")) {
            "pair.bind" -> Message.Bind(bin("pid", 16) ?: return null, bin("nonce", 32) ?: return null, text("idS") ?: return null,
                bin("ikS", 65) ?: return null, text("nameS") ?: return null, text("platform", 16) ?: return null, bin("binder", 32) ?: return null)
            "pair.offerer" -> Message.Offerer(text("idO") ?: return null, bin("ikO", 65) ?: return null, text("nameO") ?: return null, bin("sig") ?: return null)
            "pair.scanner" -> Message.Scanner(bin("sig") ?: return null)
            "pair.accept" -> Message.Accept(bin("mac", 32) ?: return null)
            "pair.done" -> Message.Done(bin("mac", 32) ?: return null)
            "pair.reject" -> Message.Reject(text("reason", 16) ?: return null)
            else -> null
        }
    }

    // endregion
}
