package dev.bridgey.android

import java.io.File
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * TLS step 4: the pure part of QR pairing over TLS against the shared vectors (docs/architecture/security/tls13/vectors/pair-v1.json,
 * generated with Python and verified with OpenSSL), the same file the Mac's PairTlsTests reads.
 */
class PairTlsTest {
    private val doc = JSONObject(File(System.getProperty("bridgey.repoRoot"), "docs/architecture/security/tls13/vectors/pair-v1.json").readText())
    private val i = doc.getJSONObject("inputs")
    private val e = doc.getJSONObject("expected")

    private fun hex(s: String) = ByteArray(s.length / 2) { s.substring(2 * it, 2 * it + 2).toInt(16).toByte() }

    private fun inputs(o: JSONObject = JSONObject()): PairTls.Inputs {
        fun pick(key: String, input: String) = hex(o.optString(key).ifEmpty { i.getString(input) })
        return PairTls.Inputs(
            ps = pick("ps", "ps_hex"), pid = pick("pid", "pid_hex"), nonce = pick("nonce", "nonce_hex"), exporter = pick("exp", "exporter_hex"),
            offererId = o.optString("idO").ifEmpty { i.getString("id_offerer") }, scannerId = o.optString("idS").ifEmpty { i.getString("id_scanner") },
            offererIdentityKey = pick("ikO", "ik_offerer_pub_hex"), scannerIdentityKey = pick("ikS", "ik_scanner_pub_hex"),
            offererLeaf = pick("leafO", "leaf_offerer_pub_hex"), scannerLeaf = pick("leafS", "leaf_scanner_pub_hex"),
        )
    }

    @Test fun everyValueOfTheVectorsIsRebuiltByteForByte() {
        val input = inputs()
        assertArrayEquals(hex(e.getString("k_bind_hex")), PairTls.bindKey(input.ps, input.pid))
        val binder = PairTls.binder(input)
        assertArrayEquals(hex(e.getString("binder_hex")), binder)
        val t = PairTls.transcript(input, binder)
        assertArrayEquals(hex(e.getString("transcript_hex")), t)
        assertArrayEquals(hex(e.getString("ctx_offerer_hex")), PairTls.context(PairTls.Role.OFFERER, t))
        assertArrayEquals(hex(e.getString("ctx_scanner_hex")), PairTls.context(PairTls.Role.SCANNER, t))
        val kDone = PairTls.doneKey(input.ps, input.exporter)
        assertArrayEquals(hex(e.getString("k_done_hex")), kDone)
        assertEquals(e.getString("code"), PairTls.code(kDone, t))
        assertArrayEquals(hex(e.getString("mac_offerer_hex")), PairTls.offererMac(kDone, t))
        assertArrayEquals(hex(e.getString("mac_scanner_hex")), PairTls.scannerMac(kDone, t))
        assertTrue(PairTls.verify(input.offererIdentityKey, PairTls.context(PairTls.Role.OFFERER, t), hex(e.getString("sig_offerer_hex"))))
        assertTrue(PairTls.verify(input.scannerIdentityKey, PairTls.context(PairTls.Role.SCANNER, t), hex(e.getString("sig_scanner_hex"))))
        assertFalse("an offerer signature is never a scanner one",
            PairTls.verify(input.offererIdentityKey, PairTls.context(PairTls.Role.SCANNER, t), hex(e.getString("sig_offerer_hex"))))
    }

    @Test fun everyNegativeCaseChangesTheBindingsAndFailsBothSignatures() {
        val negatives = doc.getJSONArray("negative")
        assertEquals(10, negatives.length())
        for (k in 0 until negatives.length()) {
            val n = negatives.getJSONObject(k)
            val input = inputs(n.getJSONObject("overrides"))
            val binder = PairTls.binder(input)
            assertArrayEquals(n.getString("name"), hex(n.getString("binder_hex")), binder)
            val t = PairTls.transcript(input, binder)
            assertArrayEquals(n.getString("name"), hex(n.getString("transcript_hex")), t)
            assertFalse(PairTls.verify(hex(i.getString("ik_offerer_pub_hex")), PairTls.context(PairTls.Role.OFFERER, t), hex(e.getString("sig_offerer_hex"))))
            assertFalse(PairTls.verify(hex(i.getString("ik_scanner_pub_hex")), PairTls.context(PairTls.Role.SCANNER, t), hex(e.getString("sig_scanner_hex"))))
            assertArrayEquals(hex(n.getString("mac_offerer_hex")), PairTls.offererMac(PairTls.doneKey(input.ps, input.exporter), t))
        }
    }

    /** Hardware 2026-12-13: the Mac's name arrived garbled because the line was decoded as ASCII. */
    @Test fun aUtf8NameSurvivesTheLineReaderAndTheCodec() {
        val name = "Tomáš – MacBook Air (2)"
        val wire = PairTls.encode(PairTls.Message.Offerer("ff185f1a-3937-46c7-af02-a48265daecbf", ByteArray(65) { 4 }, name, byteArrayOf(1)))
        val line = readQrLineBytes(java.io.ByteArrayInputStream(wire), Long.MAX_VALUE, { 0L }) {}!!
        assertEquals(name, (PairTls.decode(line) as PairTls.Message.Offerer).offererName)
    }

    @Test fun theCodecRoundTripsAndRefusesMalformedLines() {
        val bind = PairTls.Message.Bind(ByteArray(16) { 1 }, ByteArray(32) { 2 }, "id", ByteArray(65) { 4 }, "Phone", "android", ByteArray(32) { 3 })
        val line = PairTls.encode(bind)
        assertEquals('\n'.code.toByte(), line.last())
        val back = PairTls.decode(line.copyOf(line.size - 1)) as PairTls.Message.Bind
        assertArrayEquals(bind.binder, back.binder)
        assertEquals("Phone", back.scannerName)
        val done = PairTls.decode(PairTls.encode(PairTls.Message.Done(ByteArray(32) { 6 })).dropLast(1).toByteArray()) as PairTls.Message.Done
        assertArrayEquals(ByteArray(32) { 6 }, done.mac)
        assertNull("another version", PairTls.decode("""{"v":2,"kind":"pair.done","mac":"AAAA"}""".toByteArray()))
        assertNull("a short MAC", PairTls.decode("""{"v":1,"kind":"pair.accept","mac":"AAAA"}""".toByteArray()))
        assertNull("an unknown kind", PairTls.decode("""{"v":1,"kind":"qrpair.init"}""".toByteArray()))
        assertNull("oversized", PairTls.decode(ByteArray(PairTls.MAX_LINE_BYTES + 1) { 0x20 }))
    }
}
