package dev.telun.android

import android.content.SharedPreferences
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import java.util.Base64
import java.util.UUID
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** QR Pairing v1 phase 2 on the phone: the pin write (§6.4), the copy (§10.3) and the scanner path (§3.2, N7). */
class QrPairingPhase2Test {
    private val keyA = Base64.getEncoder().encodeToString(ByteArray(65) { 1 })
    private val keyB = Base64.getEncoder().encodeToString(ByteArray(65) { 2 })

    // region replacePin (compare-and-set, UUID value, commit)

    @Test
    fun replacePinCreatesRefreshesAndReplacesByCompareAndSet() {
        val trust = AndroidTrustRegistry(InMemoryPreferences())
        val id = UUID.randomUUID().toString()
        assertEquals("expected a key, found none", PinWriteResult.Failed, trust.replacePin(id, keyA, keyA, "Mac", 1))
        assertEquals(PinWriteResult.Created(id), trust.replacePin(id, null, keyA, "Studio Mac", 1))
        assertEquals("a pin appeared meanwhile", PinWriteResult.Failed, trust.replacePin(id, null, keyA, "Studio Mac", 2))
        assertEquals(PinWriteResult.Refreshed(id), trust.replacePin(id, keyA, keyA, "Other", 2))
        assertEquals("a refresh keeps the stored name", "Studio Mac", trust.record(id)!!.name)
        assertEquals("the pin changed since it was chosen", PinWriteResult.Failed, trust.replacePin(id, keyB, keyB, "x", 3))
        assertEquals(PinWriteResult.Replaced(id), trust.replacePin(id, keyA, keyB, "x", 3))
        assertEquals(keyB, trust.identityKey(id))
        assertEquals("D10: the stored name is kept", "Studio Mac", trust.record(id)!!.name)
    }

    @Test
    fun aReplacementDropsTheOldMetadata() {
        val trust = AndroidTrustRegistry(InMemoryPreferences())
        val id = UUID.randomUUID().toString()
        trust.save(id, "Mac", keyA)
        trust.updateMetadata(id, "Mac", "macos", "computer", 1, 5)
        assertEquals(PinWriteResult.Replaced(id), trust.replacePin(id, keyA, keyB, "x", 9))
        assertNull(trust.record(id)!!.platform)
        assertEquals(9L, trust.record(id)!!.lastSeenMillis)
    }

    @Test
    fun replacePinFindsTheStoredSpellingAndNeverAddsASecondPin() {
        val trust = AndroidTrustRegistry(InMemoryPreferences())
        val id = UUID.randomUUID().toString()
        trust.save(id.uppercase(), "Legacy Mac", keyA)
        assertEquals(id.uppercase(), trust.storedIdMatchingUuid(id))
        assertEquals(PinWriteResult.Failed, trust.replacePin(id, null, keyA, "n", 1))
        assertEquals(PinWriteResult.Replaced(id.uppercase()), trust.replacePin(id, keyA, keyB, "n", 1))
        assertEquals(setOf(id.uppercase()), trust.trustedDeviceIds.value)
    }

    @Test
    fun aFailedCommitIsAFailedWrite() {
        val trust = AndroidTrustRegistry(FailingCommitPreferences())
        assertEquals(PinWriteResult.Failed, trust.replacePin(UUID.randomUUID().toString(), null, keyA, "Mac", 1))
    }

    @Test
    fun aRepairPinLookupUsesTheUuidValue() {
        val registry = DeviceRegistry(AndroidTrustRegistry(InMemoryPreferences()))
        val id = UUID.randomUUID().toString()
        registry.remember(id.uppercase(), "Mac", keyA)
        assertEquals(id.uppercase(), registry.pinnedMatchingUuid(id)!!.id)
        assertNull(registry.pinnedMatchingUuid(UUID.randomUUID().toString()))
    }

    private class FailingCommitPreferences : SharedPreferences by InMemoryPreferences() {
        override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
            override fun putString(key: String, value: String?) = this
            override fun putStringSet(key: String, values: MutableSet<String>?) = this
            override fun putInt(key: String, value: Int) = this
            override fun putLong(key: String, value: Long) = this
            override fun putFloat(key: String, value: Float) = this
            override fun putBoolean(key: String, value: Boolean) = this
            override fun remove(key: String) = this
            override fun clear() = this
            override fun commit() = false
            override fun apply() = Unit
        }
    }

    // endregion

    // region Scanner: a rendered QR through ZXing reaches the strict parser unchanged

    private fun luminance(text: String, scale: Int = 4): Triple<ByteArray, Int, Int> {
        val matrix = QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, 0, 0, mapOf(EncodeHintType.ERROR_CORRECTION to ErrorCorrectionLevel.M, EncodeHintType.MARGIN to 4))
        val width = matrix.width * scale
        val height = matrix.height * scale
        val data = ByteArray(width * height) { i -> if (matrix[(i % width) / scale, (i / width) / scale]) 0 else 255.toByte() }
        return Triple(data, width, height)
    }

    @Test
    fun aRenderedPairingCodeDecodesToTheSamePayload() {
        val payload = QrPairingV1.Payload(ByteArray(16) { it.toByte() }, ByteArray(32) { 7 }, ByteArray(16) { 9 }, ByteArray(32) { 3 })
        val (data, width, height) = luminance(payload.uri)
        val text = QrFrameDecoder().decode(data, width, width, height)
        assertEquals(payload.uri, text)
        val scanned = QrPairingV1.scan(text!!) as QrPairingV1.ScanResult.Code
        assertTrue(scanned.payload.pid.contentEquals(payload.pid))
        assertTrue(scanned.payload.secret.contentEquals(payload.secret))
    }

    @Test
    fun theDecoderHandlesARowStrideWiderThanTheFrame() {
        val (data, width, height) = luminance("telun://pair?v=1&p=x", 3)
        val stride = width + 32
        val padded = ByteArray(stride * (height - 1) + width)
        for (row in 0 until height) System.arraycopy(data, row * width, padded, row * stride, width)
        assertEquals("telun://pair?v=1&p=x", QrFrameDecoder().decode(padded, stride, width, height))
    }

    @Test
    fun noCodeInTheFrameIsNull() {
        assertNull(QrFrameDecoder().decode(ByteArray(64 * 64) { 127 }, 64, 64, 64))
    }

    @Test
    fun otherCodesAreNotPairingCodes() {
        assertEquals(QrPairingV1.ScanResult.NotTelun, QrPairingV1.scan("https://example.com"))
        assertEquals(QrPairingV1.ScanResult.NewerVersion, QrPairingV1.scan("telun://pair?v=2&p=x"))
    }

    // endregion

    // region Line reader deadlines (§6.5) and incoming caps (§7.3)

    /** A stream that yields one byte per read and advances the clock by [stepMillis] each time. */
    private class DripStream(private val text: String, private val clock: LongArray, private val stepMillis: Long) : java.io.InputStream() {
        private var index = 0
        override fun read(): Int {
            clock[0] += stepMillis
            return if (index < text.length) text[index++].code else -1
        }
    }

    private fun readQrLine(input: java.io.InputStream, deadline: Long, now: () -> Long, setTimeout: (Int) -> Unit): String? =
        readQrLineBytes(input, deadline, now, setTimeout)?.toString(Charsets.UTF_8)

    @Test
    fun aLineArrivesWithinTheStepDeadline() {
        val clock = longArrayOf(0)
        val timeouts = mutableListOf<Int>()
        assertEquals("{\"a\":1}\r", readQrLine(DripStream("{\"a\":1}\r\n", clock, 10), 1_000, { clock[0] }) { timeouts += it })
        assertTrue("each read gets only the time left", timeouts.zipWithNext().all { (a, b) -> b < a })
    }

    @Test
    fun aDripFeedingPeerCannotStretchAStep() {
        val clock = longArrayOf(0)
        // One byte every 14 s never trips a per-read 15 s timeout; the step deadline still ends it.
        assertNull(readQrLine(DripStream("x".repeat(100), clock, 14_000), 15_000, { clock[0] }) {})
        assertTrue(clock[0] <= 15_000 + 14_000)
    }

    @Test
    fun aLineIsAtMostTheProtocolFrameLimitBeforeItsNewline() {
        val clock = longArrayOf(0)
        fun line(text: String) = readQrLine(DripStream(text, clock, 0), 1_000_000, { clock[0] }) {}
        val limit = MAX_PROTOCOL_FRAME_BYTES
        assertEquals("exactly the limit is a line", "x".repeat(limit), line("x".repeat(limit) + "\n"))
        assertNull("one byte more is not", line("x".repeat(limit + 1) + "\n"))
        assertNull("a megabyte without a newline", line("x".repeat(1_000_000)))
        assertNull("a megabyte with a newline", line("x".repeat(1_000_000) + "\n"))
        assertNull("the limit without a newline is no line", line("x".repeat(limit)))
    }

    @Test
    fun endOfStreamBeforeANewlineIsNoLine() {
        assertNull(readQrLine(DripStream("partial", longArrayOf(0), 1), 1_000, { 0 }) {})
    }

    // endregion

    // region Copy (§10.3, §10.6)

    @Test
    fun theCheckCodeIsGroupedAndSpokenDigitByDigit() {
        assertEquals("082 913", QrPhoneCopy.shownCode(82_913))
        assertEquals("Check code 4 8 2, 9 1 3", QrPhoneCopy.spokenCode(482_913))
    }

    @Test
    fun theCheckScreenPointsAtTheMacInsteadOfComparingDigits() {
        val check = QrPhoneCopy.make(QrPhoneState.CheckCode(1, "Studio Mac", repair = false))
        assertEquals("Click Accept on Studio Mac", check.title)
        assertFalse(check.detail!!.contains("same code"))
    }

    @Test
    fun notificationsNeverCarryTheCode() {
        listOf(
            QrPhoneState.CheckCode(482_913, "Studio Mac", repair = false),
            QrPhoneState.ConfirmReplace(482_913, "Studio Mac"),
            QrPhoneState.ConfirmReplace(482_913, "Studio Mac", beforeAccept = true),
            QrPhoneState.Paired("Studio Mac"),
            QrPhoneState.Failed(QrPhoneOutcome.DECLINED, "Studio Mac"),
        ).forEach { state ->
            val (title, body) = QrPairingNotifications.text(state)!!
            assertFalse("$state", (title + body).contains("482") || (title + body).contains("913"))
        }
        assertNull(QrPairingNotifications.text(QrPhoneState.Scanning(null)))
        assertNull(QrPairingNotifications.text(QrPhoneState.Idle))
    }

    @Test
    fun onlyTheReplaceConfirmationSaysSettingsStartFresh() {
        val replace = QrPhoneCopy.make(QrPhoneState.ConfirmReplace(1, "Studio Mac"))
        assertEquals("Replace pairing with Studio Mac?", replace.title)
        assertEquals("Replace", replace.primary)
        assertTrue(replace.detail!!.contains("start fresh"))
        assertTrue("QR v1 asks after the Mac accepted", replace.detail!!.contains("Studio Mac accepted"))
        val early = QrPhoneCopy.make(QrPhoneState.ConfirmReplace(1, "Studio Mac", beforeAccept = true))
        assertEquals("Replace pairing with Studio Mac?", early.title)
        assertTrue(early.detail!!.contains("start fresh"))
        assertFalse("pair-v1 asks before the Mac's Accept (PV1-2)", early.detail!!.contains("accepted"))
        assertTrue(early.detail!!.contains("Then click Accept on Studio Mac"))
        assertFalse(QrPhoneCopy.make(QrPhoneState.CheckCode(1, "Studio Mac", repair = true)).detail!!.contains("start fresh"))
        assertNull("no accept on the phone: Accept is on the Mac", QrPhoneCopy.make(QrPhoneState.CheckCode(1, "M", repair = false)).primary)
    }

    @Test
    fun scanHintsAndFailuresUseTheNormativeCopy() {
        assertEquals("This code is from another Mac. Scan the code on Studio Mac.", QrPhoneCopy.hint(QrScanHint.OTHER_MAC, "Studio Mac"))
        assertEquals("Studio Mac is already paired with this phone",
            QrPhoneCopy.make(QrPhoneState.Failed(QrPhoneOutcome.ALREADY_PAIRED, "Studio Mac")).title)
        assertEquals("This code was already used", QrPhoneCopy.make(QrPhoneState.Failed(QrPhoneOutcome.BUSY)).title)
        assertEquals("Studio Mac didn't finish pairing", QrPhoneCopy.make(QrPhoneState.Failed(QrPhoneOutcome.DIDNT_FINISH, "Studio Mac")).title)
        assertEquals("Paired with Studio Mac", QrPhoneCopy.make(QrPhoneState.Paired("Studio Mac")).title)
    }

    @Test
    fun aMacThatWasFoundButNotReachedIsNotReportedAsMissing() {
        val missing = QrPhoneCopy.make(QrPhoneState.Failed(QrPhoneOutcome.CANT_FIND, "Studio Mac"))
        val unreachable = QrPhoneCopy.make(QrPhoneState.Failed(QrPhoneOutcome.CANT_CONNECT, "Studio Mac"))
        assertEquals("Can't find your Mac", missing.title)
        assertEquals("Found your Mac, but couldn't connect", unreachable.title)
        assertTrue(unreachable.detail.orEmpty().contains("Studio Mac") && unreachable.detail.orEmpty().contains("weak Wi\u2011Fi"))
        assertEquals("Scan again", unreachable.primary)
    }

    // endregion
}
