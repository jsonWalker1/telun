package dev.bridgey.android

import java.io.File
import java.security.MessageDigest
import java.util.Base64
import kotlin.random.Random
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The QR payload (docs/QR_PAIRING_V1.md §3.2) and the explicit point check pair-v1 uses, against
 * protocol/test-vectors/qr-pairing-v1.json (an independent Python reference). The rest of that file pinned the QR v1
 * handshake, gone since TLS step 5. Mirror of the Mac's QrPairingV1Tests.
 */
class QrPairingV1Test {
    private val q = QrPairingV1
    private val json = JSONObject(File(System.getProperty("bridgey.repoRoot"), "protocol/test-vectors/qr-pairing-v1.json").readText())
    private val inputs = json.getJSONObject("inputs")
    private val expected = json.getJSONObject("expected")

    private fun input(key: String): ByteArray = Base64.getDecoder().decode(inputs.getString(key))
    private fun data(key: String): ByteArray = Base64.getDecoder().decode(expected.getString(key))
    private fun text(key: String): String = expected.getString(key)
    private fun sha(d: ByteArray) = MessageDigest.getInstance("SHA-256").digest(d)

    // region Payload

    @Test
    fun theQrPayloadMatchesTheVectorBothWays() {
        val scanned = q.scan(text("uri")) as QrPairingV1.ScanResult.Code
        val payload = scanned.payload
        assertArrayEquals(input("pid"), payload.pid)
        assertArrayEquals(input("ps"), payload.secret)
        assertArrayEquals(data("mid"), payload.macId)
        assertArrayEquals(q.uuidBytes(inputs.getString("macDeviceId")), payload.macId)
        assertArrayEquals(sha(input("macIdentityKey")), payload.macFingerprint)
        assertEquals(text("uri"), payload.uri)
        assertTrue(payload.uri.toByteArray().size <= 200)
    }

    @Test
    fun onlyTheExactGrammarIsAPairingCode() {
        val uri = text("uri")
        val bad = listOf(
            "", "bridgey://pair", "https://example.com/?v=1", "$uri&x=1", "$uri ", " $uri",
            uri.replace("&s=", "&S="),
            uri.replace("?v=1&p=", "?v=1&s="),
            uri.replace("bridgey://", "BRIDGEY://"),
            uri.dropLast(1),
            uri + "A",
            uri.replace("_", "%5F"),
            uri.replace("_", "/"),
        )
        bad.forEach { assertEquals(it, QrPairingV1.ScanResult.NotBridgey, q.scan(it)) }
        assertEquals(QrPairingV1.ScanResult.NewerVersion, q.scan(uri.replace("?v=1&", "?v=2&")))
        assertEquals(QrPairingV1.ScanResult.NewerVersion, q.scan(uri.replace("?v=1&", "?v=12&")))
    }

    /** The four `key=value` fields of the vector URI, in order: p, s, m, f. */
    private fun fields() = text("uri").removePrefix("bridgey://pair?v=1&").split("&")

    @Test
    fun everyVersionFormIsClassifiedAsTheSpecificationSays() {
        // §3.2: `v` is the single ASCII digit 1; any other `v` with an otherwise valid prefix is "update Bridgey".
        val body = text("uri").removePrefix("bridgey://pair?v=1&")
        fun scan(v: String) = q.scan("bridgey://pair?v=$v&$body")
        assertTrue(scan("1") is QrPairingV1.ScanResult.Code)
        listOf("0", "2", "01", "10", "007", "99999999999999999999").forEach {
            assertEquals("v=$it", QrPairingV1.ScanResult.NewerVersion, scan(it))
        }
        // Not digits only, or not ASCII digits: not a Bridgey code at all.
        listOf("", "1x", "x", "-1", "+1", "%31", "\uFF11", "\u0661", " 1", "1 ", "1.0", "1e0", "0x1", "1,", "1\u0301").forEach {
            assertEquals("v=$it", QrPairingV1.ScanResult.NotBridgey, scan(it))
        }
        assertEquals(QrPairingV1.ScanResult.NotBridgey, q.scan("bridgey://pair?v=2"))
        assertEquals(QrPairingV1.ScanResult.NotBridgey, q.scan("bridgey://pair?v="))
        assertEquals(QrPairingV1.ScanResult.NotBridgey, q.scan("bridgey://pair?v=&"))
        assertEquals(QrPairingV1.ScanResult.NewerVersion, q.scan("bridgey://pair?v=2&"))
        assertEquals("a newer shape is not parsed", QrPairingV1.ScanResult.NewerVersion, q.scan("bridgey://pair?v=2&anything=else"))
    }

    @Test
    fun everyMalformedShapeOfAVersionOneCodeIsNotAPairingCode() {
        val (p, s, m, f) = fields()
        val pv = p.drop(2)
        val head = "bridgey://pair?v=1"
        val bad = listOf(
            "$head&$p&$s&$m",                          // a field missing
            "$head&$p&$s&$m&$f&$f",                    // one too many
            "$head&$p&$s&$m&$f&",                      // trailing separator
            "$head&&$p&$s&$m&$f",                      // leading empty field
            "$head&$p&&$s&$m&$f",                      // empty field between
            "$head&p=&$s&$m&$f", "$head&$p&$s&$m&f=",  // empty values
            "$head&$p&$p&$m&$f",                       // duplicate key
            "$head&$s&$p&$m&$f",                       // another order
            "$head&p=$pv=&$s&$m&$f",                   // padding
            "$head&p=+${pv.drop(1)}&$s&$m&$f",         // standard base64 alphabet
            "$head&p=/${pv.drop(1)}&$s&$m&$f",
            "$head&p=${pv.take(5)} ${pv.drop(6)}&$s&$m&$f",   // a space inside
            "$head&p=${pv.take(5)}\t${pv.drop(6)}&$s&$m&$f", // a tab inside
            "$head&p=${pv.take(5)}\n${pv.drop(6)}&$s&$m&$f", // a newline inside
            "$head&$p&$s&$m&$f\u0000", "$head&$p&$s&$m&$f\n", "$head&$p&$s&$m&$f\r\n",
            "$head&p=\u0410${pv.drop(1)}&$s&$m&$f",   // Cyrillic look-alike of 'A'
            "$head&$p&$s&$m&$f\u0301",                // a combining mark after the last character
            "$head&$p&$s&$m&$f#x", "$head&$p&$s&$m&$f?", "$head&$p%26$s&$m&$f",
            "$head&P=$pv&$s&$m&$f", "bridgey://pair?V=1&$p&$s&$m&$f",
            "bridgey://pair/?v=1&$p&$s&$m&$f", "bridgey:/pair?v=1&$p&$s&$m&$f", "bridgey://pair?v=1$p&$s&$m&$f",
        )
        bad.forEach { assertEquals(it, QrPairingV1.ScanResult.NotBridgey, q.scan(it)) }
        assertTrue("the unmodified code still scans", q.scan("$head&$p&$s&$m&$f") is QrPairingV1.ScanResult.Code)
    }

    @Test(timeout = 20_000)
    fun hugeInputsAreRejectedQuicklyAndWithoutFailing() {
        val (p, s, m, f) = fields()
        val big = 1_000_000
        val head = "bridgey://pair?v=1"
        assertEquals(QrPairingV1.ScanResult.NotBridgey, q.scan("$head&$p&$s&$m&$f" + "A".repeat(big)))
        assertEquals(QrPairingV1.ScanResult.NotBridgey, q.scan("$head&p=" + "A".repeat(big)))
        assertEquals(QrPairingV1.ScanResult.NotBridgey, q.scan("$head&$p&$s&$m&$f" + "&".repeat(big)))
        assertEquals(QrPairingV1.ScanResult.NotBridgey, q.scan(head + "&".repeat(big)))
        assertEquals(QrPairingV1.ScanResult.NotBridgey, q.scan("bridgey://pair?v=" + "9".repeat(big)))
        assertEquals(QrPairingV1.ScanResult.NewerVersion, q.scan("bridgey://pair?v=" + "9".repeat(big) + "&x"))
        assertEquals(QrPairingV1.ScanResult.NotBridgey, q.scan("x".repeat(big)))
        assertEquals(QrPairingV1.ScanResult.NotBridgey, q.scan("bridgey://pair?v=1&" + "p=A&".repeat(big / 4)))
    }

    @Test
    fun aNonCanonicalBase64UrlFieldIsRejected() {
        val pid = q.base64Url(input("pid"))
        val chars = pid.toCharArray()
        chars[21] = if (chars[21] == 'w') 'x' else 'w'
        assertEquals(QrPairingV1.ScanResult.NotBridgey, q.scan(text("uri").replace(pid, String(chars))))
    }

    // endregion

    // region Point validation (L4)

    @Test
    fun everyInvalidPointIsRejectedByTheExplicitCheck() {
        val invalid = json.getJSONObject("invalidPoints")
        invalid.keys().forEach { name ->
            val raw = Base64.getDecoder().decode(invalid.getString(name))
            assertNull(name, q.validatedPoint(raw))
        }
        assertNotNull(q.validatedPoint(data("macEphemeralKey")))
    }

    /** B-1: a coordinate sent as c + p is refused; the reduced twin of the same point is accepted. */
    @Test
    fun unreducedCoordinatesAreRejectedAndTheirReducedTwinsAccepted() {
        val invalid = json.getJSONObject("invalidPoints")
        val twins = json.getJSONObject("reducedTwins")
        assertEquals(setOf("xPlusP", "yPlusP"), twins.keys().asSequence().toSet())
        twins.keys().forEach { name ->
            assertNull(name, q.validatedPoint(Base64.getDecoder().decode(invalid.getString(name))))
            val reduced = Base64.getDecoder().decode(twins.getString(name))
            assertNotNull(name, q.validatedPoint(reduced))
            assertNotNull(name, q.publicKey(reduced))
        }
    }

    // endregion
}
