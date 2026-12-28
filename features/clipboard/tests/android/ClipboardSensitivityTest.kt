package dev.telun.android

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 2FA codes and passwords (owner + security review 2026-12-28): the code's shape, the decision, the wire form. */
class ClipboardSensitivityTest {
    @Test fun aCodeIsSixToEightAsciiDigits() {
        assertEquals("123456", TwoFactorCode.normalize("123456"))
        assertEquals("1234567", TwoFactorCode.normalize("1234567"))
        assertEquals("12345678", TwoFactorCode.normalize("12345678"))
        assertEquals("123456", TwoFactorCode.normalize("123 456"))
        assertEquals("123456", TwoFactorCode.normalize("123-456"))
        assertEquals("12345678", TwoFactorCode.normalize("1234 5678"))
        assertEquals("123456", TwoFactorCode.normalize("  123456\n"))
    }

    @Test fun anythingElseIsNotACode() {
        assertNull(TwoFactorCode.normalize("12345")) // five digits: mostly a PIN
        assertNull(TwoFactorCode.normalize("1234"))
        assertNull(TwoFactorCode.normalize("123456789"))
        assertNull(TwoFactorCode.normalize("12 34 56")) // two separators
        assertNull(TwoFactorCode.normalize("123--456"))
        assertNull(TwoFactorCode.normalize("12345 6")) // a separator must split two groups of 3-4
        assertNull(TwoFactorCode.normalize("١٢٣٤٥٦")) // Arabic-Indic digits are not ASCII
        assertNull(TwoFactorCode.normalize("１２３４５６")) // nor full-width ones
        assertNull(TwoFactorCode.normalize("ABC123")) // alphanumeric (e.g. Steam) is not a code
        assertNull(TwoFactorCode.normalize("123_456"))
        assertNull(TwoFactorCode.normalize(""))
    }

    @Test fun anUnmarkedClipIsSentAsItIs() {
        assertEquals(ClipboardDecision.Send("123456", null), ClipboardDecision.of(false, "123456", refusePasswords = true, allowCodes = false))
        assertEquals(ClipboardDecision.Send("hello", null), ClipboardDecision.of(false, "hello", refusePasswords = true, allowCodes = false))
    }

    @Test fun byDefaultNeitherCodesNorPasswordsGo() {
        assertEquals(ClipboardDecision.RefuseCode, ClipboardDecision.of(true, "123 456", refusePasswords = true, allowCodes = false))
        assertEquals(ClipboardDecision.RefusePassword, ClipboardDecision.of(true, "hunter2", refusePasswords = true, allowCodes = false))
    }

    @Test fun allowedCodesGoAsDigitsWhilePasswordsStay() {
        assertEquals(ClipboardDecision.Send("123456", SensitiveKind.CODE), ClipboardDecision.of(true, "123 456", refusePasswords = true, allowCodes = true))
        assertEquals(ClipboardDecision.RefusePassword, ClipboardDecision.of(true, "hunter2", refusePasswords = true, allowCodes = true))
        assertEquals(ClipboardDecision.RefusePassword, ClipboardDecision.of(true, "12345", refusePasswords = true, allowCodes = true))
    }

    @Test fun withPasswordsSentCodesGoToo() {
        assertEquals(ClipboardDecision.Send("123456", SensitiveKind.CODE), ClipboardDecision.of(true, "123456", refusePasswords = false, allowCodes = false))
        assertEquals(ClipboardDecision.Send("hunter2", SensitiveKind.PASSWORD), ClipboardDecision.of(true, "hunter2", refusePasswords = false, allowCodes = false))
    }

    @Test fun theWireFormIsRichVersionTwoWithoutHtml() {
        val json = JSONObject(encodeSensitiveClipboard("123456", SensitiveKind.CODE).toString(Charsets.UTF_8))
        assertEquals(2, json.getInt("version"))
        assertEquals("123456", json.getString("text"))
        assertEquals("code", json.getString("sensitive"))
        assertFalse(json.has("html"))
        assertEquals("password", JSONObject(encodeSensitiveClipboard("x", SensitiveKind.PASSWORD).toString(Charsets.UTF_8)).getString("sensitive"))
    }

    @Test fun theMacsProtectionIsReadFromItsLinkFeatureState() {
        val features = JSONObject(TelunFeature.entries.associate { it.key to true })
        val old = JSONObject().put("version", 1).put("features", features).toString().toByteArray()
        assertEquals(false, parseLinkFeatureState(old) { featureEnabledByLegacyPeer(it) }?.get(ClipboardSensitivity.MAC_CAPABILITY))
        features.put(ClipboardSensitivity.MAC_CAPABILITY, true)
        val new = JSONObject().put("version", 1).put("features", features).toString().toByteArray()
        assertEquals(true, parseLinkFeatureState(new) { featureEnabledByLegacyPeer(it) }?.get(ClipboardSensitivity.MAC_CAPABILITY))
    }

    @Test fun refusalsSayWhyAndWhere() {
        assertTrue(ClipboardSensitivity.message(ClipboardSendResult.REFUSED_CODE, "Clipboard").contains("Allow 2FA codes"))
        assertTrue(ClipboardSensitivity.message(ClipboardSendResult.REFUSED_PASSWORD, "Clipboard").contains("Don't send passwords"))
        assertTrue(ClipboardSensitivity.macTooOld("MacBook").contains("Update"))
        assertEquals("Code sent to MacBook. It clears from the Mac in 1 minute.", ClipboardSensitivity.delivered(SensitiveKind.CODE, "MacBook"))
        // Code review 2026-12-28: the tile's toast names the Mac.
        assertEquals("Code sent to MacBook. It clears from the Mac in 1 minute.",
            ClipboardSensitivity.tileMessage(ClipboardSendResult.DELIVERED, SensitiveKind.CODE, "MacBook"))
        assertEquals("Clipboard sent to MacBook", ClipboardSensitivity.tileMessage(ClipboardSendResult.DELIVERED, null, "MacBook"))
        assertEquals(ClipboardSensitivity.macTooOld("MacBook"), ClipboardSensitivity.tileMessage(ClipboardSendResult.MAC_TOO_OLD, SensitiveKind.CODE, "MacBook"))
        assertEquals("Clipboard is empty", ClipboardSensitivity.tileMessage(ClipboardSendResult.EMPTY, null, null))
    }
}
