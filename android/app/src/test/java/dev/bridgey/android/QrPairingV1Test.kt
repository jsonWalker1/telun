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
 * QR Pairing v1 phase 1: every byte against protocol/test-vectors/qr-pairing-v1.json (an independent Python
 * reference), plus the negative cases of docs/QR_PAIRING_V1.md §11.2 that need no network. Mirror of the
 * Mac's QrPairingV1Tests.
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

    @Test
    fun theWholeHandshakeMatchesTheIndependentReference() {
        val pid = input("pid")
        val hsid = inputs.getString("hsid")
        val ikM = input("macIdentityKey")
        val ikP = input("phoneIdentityKey")
        val ePrivate = q.privateKey(input("phoneEphemeralPrivate"))
        val mPrivate = q.privateKey(input("macEphemeralPrivate"))
        val eP = data("phoneEphemeralKey")
        val eM = data("macEphemeralKey")

        val ctx = q.context(pid, data("mid"), data("mfp"), hsid)
        assertArrayEquals(data("ctx"), ctx)
        val early = QrPairingV1.EarlySecret(input("ps"))
        assertArrayEquals(data("es"), early.es)
        assertArrayEquals(data("binderKey"), early.binderKey)
        val binder = early.binder(ctx, eP, input("phoneNonce"))
        assertArrayEquals(data("binder"), binder)
        val t1 = q.item(0x10, eP) + q.item(0x11, input("phoneNonce")) + q.item(0x12, binder)
        assertArrayEquals(data("t1"), t1)

        val z = q.sharedSecret(mPrivate, eP)!!
        assertArrayEquals(data("z"), z)
        assertArrayEquals(z, q.sharedSecret(ePrivate, eM))
        val t2 = q.item(0x20, eM) + q.item(0x21, input("macNonce"))
        val th2 = q.transcriptHash(ctx, t1, t2)
        assertArrayEquals(data("th2"), th2)
        val hs = early.handshake(z, th2)
        assertArrayEquals(data("hs"), hs.hs)
        assertArrayEquals(data("m2pHandshakeSecret"), hs.macToPhone.secret)
        assertArrayEquals(data("p2mHandshakeSecret"), hs.phoneToMac.secret)
        assertArrayEquals(data("m2pKey"), hs.macToPhone.key)
        assertArrayEquals(data("m2pIv"), hs.macToPhone.iv)
        assertArrayEquals(data("m2pFinishedKey"), hs.macToPhone.finishedKey)
        assertArrayEquals(data("p2mKey"), hs.phoneToMac.key)
        assertArrayEquals(data("p2mIv"), hs.phoneToMac.iv)
        assertArrayEquals(data("p2mFinishedKey"), hs.phoneToMac.finishedKey)
        assertArrayEquals(data("ms"), hs.master)

        val idM = q.item(0x30, inputs.getString("macDeviceId").toByteArray()) + q.item(0x31, inputs.getString("macName").toByteArray()) +
            q.item(0x32, ikM)
        val sigMInput = q.signatureInput(true, q.transcriptHash(ctx, t1, t2, idM))
        assertArrayEquals(data("macSignatureInput"), sigMInput)
        val sigM = input("macSignature")
        assertTrue(q.verifySignature(ikM, sigMInput, sigM))
        val finM = q.mac(hs.macToPhone.finishedKey, q.transcriptHash(ctx, t1, t2, idM, q.item(0x33, sigM)))
        val t3 = idM + q.item(0x33, sigM) + q.item(0x34, finM)
        assertArrayEquals(data("t3"), t3)
        val record3 = QrPairingV1.OneShotSealer(hs.macToPhone).seal(t3, q.macAuthAad(pid))
        assertArrayEquals(data("macAuthRecord"), record3)
        assertArrayEquals(t3, q.open(record3, hs.macToPhone, q.macAuthAad(pid)))
        val macAuth = q.parseAuthentication(t3, mac = true)!!
        assertEquals(inputs.getString("macDeviceId"), macAuth.deviceId)
        assertEquals(inputs.getString("macName"), macAuth.name)
        assertArrayEquals(ikM, macAuth.identityKey)
        assertArrayEquals(idM, macAuth.identityItems)
        assertTrue(q.macEquals(macAuth.finished, finM))

        val idP = q.item(0x40, inputs.getString("phoneDeviceId").toByteArray()) + q.item(0x41, inputs.getString("phoneName").toByteArray()) +
            q.item(0x42, ikP) + q.item(0x45, "android".toByteArray())
        val sigPInput = q.signatureInput(false, q.transcriptHash(ctx, t1, t2, t3, idP))
        assertArrayEquals(data("phoneSignatureInput"), sigPInput)
        val sigP = input("phoneSignature")
        assertTrue(q.verifySignature(ikP, sigPInput, sigP))
        assertFalse("contexts never cross", q.verifySignature(ikP, sigMInput, sigP))
        val finP = q.mac(hs.phoneToMac.finishedKey, q.transcriptHash(ctx, t1, t2, t3, idP, q.item(0x43, sigP)))
        val t4 = idP + q.item(0x43, sigP) + q.item(0x44, finP)
        assertArrayEquals(data("t4"), t4)
        assertArrayEquals(data("phoneAuthRecord"), QrPairingV1.OneShotSealer(hs.phoneToMac).seal(t4, q.phoneAuthAad(pid)))
        val phoneAuth = q.parseAuthentication(t4, mac = false)!!
        assertEquals(inputs.getString("phoneDeviceId"), phoneAuth.deviceId)
        assertArrayEquals(idP, phoneAuth.identityItems)

        val th4 = q.transcriptHash(ctx, t1, t2, t3, t4)
        assertArrayEquals(data("th4"), th4)
        val doneM = hs.doneMac(th4)
        assertArrayEquals(data("doneMac"), doneM)
        val th5 = q.transcriptHash(ctx, t1, t2, t3, t4, q.item(0x50, doneM))
        assertArrayEquals(data("donePhone"), hs.donePhone(th4, th5))
        assertEquals(expected.getInt("checkCode"), hs.checkCode(th4))
        assertArrayEquals(data("sessionKey"), hs.sessionKey(th4))
        assertEquals(text("sessionId"), hs.sessionId(th4))
        assertTrue(q.isLowercaseUuid(hs.sessionId(th4)))
    }

    // region Negative cases (§11.2 without network)

    @Test
    fun everyInvalidEphemeralKeyIsRejectedByTheExplicitCheck() {
        val invalid = json.getJSONObject("invalidPoints")
        val private = q.privateKey(input("phoneEphemeralPrivate"))
        invalid.keys().forEach { name ->
            val raw = Base64.getDecoder().decode(invalid.getString(name))
            assertNull(name, q.validatedPoint(raw))
            assertNull(name, q.sharedSecret(private, raw))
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

    @Test
    fun aTamperedRecordOrWrongContextNeverOpens() {
        val early = QrPairingV1.EarlySecret(input("ps"))
        val hs = early.handshake(data("z"), data("th2"))
        val record = data("macAuthRecord")
        val pid = input("pid")
        assertNotNull(q.open(record, hs.macToPhone, q.macAuthAad(pid)))
        listOf(0, record.size / 2, record.size - 1).forEach { index ->
            val tampered = record.copyOf().also { it[index] = (it[index].toInt() xor 1).toByte() }
            assertNull("byte $index", q.open(tampered, hs.macToPhone, q.macAuthAad(pid)))
        }
        assertNull("other direction's AAD", q.open(record, hs.macToPhone, q.phoneAuthAad(pid)))
        assertNull("other pid", q.open(record, hs.macToPhone, q.macAuthAad(ByteArray(16))))
        assertNull("reflection", q.open(record, hs.phoneToMac, q.macAuthAad(pid)))
        assertNull("oversized", q.open(ByteArray(600), hs.macToPhone, q.macAuthAad(pid)))
    }

    @Test
    fun aWrongSecretGivesAnotherBinder() {
        val right = QrPairingV1.EarlySecret(input("ps")).binder(data("ctx"), data("phoneEphemeralKey"), input("phoneNonce"))
        val wrong = QrPairingV1.EarlySecret(ByteArray(32)).binder(data("ctx"), data("phoneEphemeralKey"), input("phoneNonce"))
        assertTrue(q.macEquals(right, data("binder")))
        assertFalse(q.macEquals(wrong, data("binder")))
    }

    @Test
    fun authenticationPayloadsMustBeExact() {
        val t3 = data("t3")
        val t4 = data("t4")
        assertNotNull(q.parseAuthentication(t3, mac = true))
        assertNull("a Mac payload is not a phone payload", q.parseAuthentication(t3, mac = false))
        assertNull(q.parseAuthentication(t4, mac = true))
        assertNull("extra item", q.parseAuthentication(t3 + q.item(0x35, byteArrayOf(1)), mac = true))
        assertNull("truncated", q.parseAuthentication(t3.copyOf(t3.size - 1), mac = true))
        val phoneId = inputs.getString("phoneDeviceId")
        val base = q.item(0x41, "P".toByteArray()) + q.item(0x42, input("phoneIdentityKey"))
        val tail = q.item(0x43, ByteArray(70) { 1 }) + q.item(0x44, ByteArray(32))
        assertNull("upper case (N6)", q.parseAuthentication(q.item(0x40, phoneId.uppercase().toByteArray()) + base + q.item(0x45, "android".toByteArray()) + tail, mac = false))
        assertNull("another platform", q.parseAuthentication(q.item(0x40, phoneId.toByteArray()) + base + q.item(0x45, "macos".toByteArray()) + tail, mac = false))
        assertNull("short UUID form", q.parseAuthentication(q.item(0x40, "1-1-1-1-1".padEnd(36, '0').toByteArray()) + base + q.item(0x45, "android".toByteArray()) + tail, mac = false))
        assertNotNull(q.parseAuthentication(q.item(0x40, phoneId.toByteArray()) + base + q.item(0x45, "android".toByteArray()) + tail, mac = false))
    }

    /**
     * B-1 (M2.2, P0-3): an identity key that fails point validation makes the whole auth payload invalid, in
     * the Mac's M3 and in the phone's M4. Mirror of the Mac's `testAnInvalidIdentityKeyInTheAuthPayloadIsRejected`.
     */
    @Test
    fun anInvalidIdentityKeyInTheAuthPayloadIsRejected() {
        val hs = QrPairingV1.EarlySecret(input("ps")).handshake(data("z"), data("th2"))
        val pid = input("pid")
        val payloads = listOf(
            Triple("M3", q.open(data("macAuthRecord"), hs.macToPhone, q.macAuthAad(pid))!!, input("macIdentityKey")) to true,
            Triple("M4", q.open(data("phoneAuthRecord"), hs.phoneToMac, q.phoneAuthAad(pid))!!, input("phoneIdentityKey")) to false,
        )
        val invalid = json.getJSONObject("invalidPoints")
        val tried = mutableSetOf<String>()
        payloads.forEach { (payload, isMac) ->
            val (label, plaintext, key) = payload
            assertNotNull("control: the untouched $label payload parses", q.parseAuthentication(plaintext, isMac))
            val at = indexOf(plaintext, key)
            assertTrue("the identity key sits in the $label payload", at >= 0)
            invalid.keys().forEach { name ->
                val bad = Base64.getDecoder().decode(invalid.getString(name))
                if (bad.size != 65) return@forEach
                val tampered = plaintext.copyOf().also { bad.copyInto(it, at) }
                assertNull("$name in $label", q.parseAuthentication(tampered, isMac))
                tried += name
            }
        }
        assertTrue("the off-curve and both unreduced points were tried: $tried", tried.containsAll(listOf("offCurve", "xPlusP", "yPlusP")))
    }

    private fun indexOf(haystack: ByteArray, needle: ByteArray): Int {
        for (start in 0..haystack.size - needle.size) {
            if ((needle.indices).all { haystack[start + it] == needle[it] }) return start
        }
        return -1
    }

    // endregion

    // region Strict messages (N5)

    private val id = "3f2c9e1a-7b4d-4c8e-9a21-5d6e7f809a1b"

    @Test
    fun everyMessageRoundTrips() {
        val messages = listOf(
            QrPairingMessage.Initiate(id, ByteArray(16), data("phoneEphemeralKey"), ByteArray(32), ByteArray(32)),
            QrPairingMessage.Response(id, data("macEphemeralKey"), ByteArray(32)),
            QrPairingMessage.MacAuth(id, data("macAuthRecord")),
            QrPairingMessage.PhoneAuth(id, data("phoneAuthRecord")),
            QrPairingMessage.Done(id, ByteArray(32)),
        ) + QrPairingMessage.RejectReason.entries.map { QrPairingMessage.Reject(id, it) }
        messages.forEach { message ->
            val decoded = QrPairingMessage.decode(message.encoded())
            assertNotNull(message.encoded(), decoded)
            assertEquals(message.encoded(), decoded!!.encoded())
            assertEquals(message::class, decoded::class)
        }
    }

    @Test
    fun anythingNotExactlyTheSchemaIsRejected() {
        val good = QrPairingMessage.Done(id, ByteArray(32)).encoded()
        val mac = Base64.getEncoder().encodeToString(ByteArray(32))
        val bad = listOf(
            good.replace("}", ",\"extra\":\"x\"}"),
            good.replace("}", ",\"mac\":\"$mac\"}"),
            good.replace(id, id.uppercase()),
            good.replace(mac, Base64.getEncoder().encodeToString(ByteArray(31))),
            good.replace("\"$mac\"", "\"${mac.dropLast(1)}\""),
            good + "x", "[$good]", "", "{}",
            good.replace("qrpair.done", "qrpair.unknown"),
            good.replace("qrpair.done", "pairing.confirm"),
            "{\"kind\":\"qrpair.reject\",\"sessionId\":\"$id\",\"reason\":\"nope\"}",
            "{\"kind\":\"qrpair.done\",\"sessionId\":\"$id\",\"mac\":\"\\u0041${mac.drop(1)}\"}",
            "{\"kind\":\"qrpair.done\",\"sessionId\":\"$id\",\"mac\":{\"x\":1}}",
        )
        bad.forEach { assertNull(it, QrPairingMessage.decode(it)) }
        val initiate = QrPairingMessage.Initiate(id, ByteArray(16), data("phoneEphemeralKey"), ByteArray(32), ByteArray(32)).encoded()
        listOf("true", "\"1\"", "2", "1.0", "01", "-1", "1e0").forEach { version ->
            assertNull(version, QrPairingMessage.decode(initiate.replace("\"v\":1", "\"v\":$version")))
        }
    }

    /** B-2: the line is printable ASCII (0x20-0x7E); no control characters, no non-ASCII look-alikes. */
    @Test
    fun onlyPrintableAsciiLinesAreDecoded() {
        val good = QrPairingMessage.Response(id, data("phoneEphemeralKey"), ByteArray(32)).encoded()
        assertNotNull(QrPairingMessage.decode(good))
        assertNotNull("space stays allowed", QrPairingMessage.decode(good.replace(",", " , ")))
        val bad = listOf(
            good.replace("ephemeralKey", "ephemeral\u212Aey"),
            good.replace("\"nonce\"", "\"n\u043Ence\""),
            good.replace("\"kind\"", "\"kind\u0301\""),
            good.replace(",", "\u00A0,"),
            good.replace(",", "\t,"), good.replace(",", "\n,"), good.replace(",", "\r,"), good + "\n",
            good.replace("}", "\u0000}"), good.replace("}", "\u007F}"),
            "\uFEFF" + good,
        )
        bad.forEach {
            assertNull(it, QrPairingMessage.decode(it))
            assertNull(it, StrictJson.parse(it))
        }
    }

    /** B-4: a direction key seals one record; the second attempt fails. */
    @Test
    fun aSealerSealsExactlyOnce() {
        val keys = QrPairingV1.EarlySecret(input("ps")).handshake(data("z"), data("th2")).macToPhone
        val aad = q.macAuthAad(input("pid"))
        val sealer = QrPairingV1.OneShotSealer(keys)
        assertArrayEquals(data("macAuthRecord"), sealer.seal(data("t3"), aad))
        assertTrue(runCatching { sealer.seal(data("t3"), aad) }.exceptionOrNull() is IllegalStateException)
        assertTrue(runCatching { sealer.seal("other".toByteArray(), aad) }.exceptionOrNull() is IllegalStateException)
    }

    @Test
    fun randomMutationsNeverCrash() {
        val random = Random(20261108)
        val seeds = listOf(text("uri"), QrPairingMessage.MacAuth(id, data("macAuthRecord")).encoded())
        seeds.forEach { seed ->
            repeat(2_000) {
                val chars = StringBuilder(seed)
                repeat(random.nextInt(1, 5)) {
                    if (chars.isEmpty()) return@repeat
                    val index = random.nextInt(chars.length)
                    when (random.nextInt(3)) {
                        0 -> chars.setCharAt(index, random.nextInt(0x20, 0x7F).toChar())
                        1 -> chars.deleteCharAt(index)
                        else -> chars.insert(index, random.nextInt(0, 0x100).toChar())
                    }
                }
                q.scan(chars.toString())
                QrPairingMessage.decode(chars.toString())
            }
        }
        repeat(2_000) { q.parseAuthentication(random.nextBytes(random.nextInt(0, 200)), random.nextBoolean()) }
    }

    // endregion
}
