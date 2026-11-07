package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class IdentityReverificationTest {
    private val phone = "11111111-1111-4111-8111-111111111111"
    private val other = "22222222-2222-4222-8222-222222222222"

    @Test
    fun aChangedKeyIsRefusedAndNeverReplacedWithoutTheUsersRequest() {
        val reverification = IdentityReverification()
        assertEquals(IdentityDecision.REJECT, reverification.decide(TrustEvaluation.IDENTITY_MISMATCH, phone))
        reverification.keyRefused(phone)
        assertEquals("a mismatch alone never replaces a pin", IdentityDecision.REJECT, reverification.decide(TrustEvaluation.IDENTITY_MISMATCH, phone))
        assertFalse("and never shows a code on its own", reverification.requiresCode(phone))
        assertEquals(listOf(phone to false), reverification.pending())
    }

    @Test
    fun onlyARefusedDeviceCanBeVerifiedWithTheCode() {
        // Verifying from the side that still trusts the device can never succeed: the pin that must
        // change lives on the other side.
        val reverification = IdentityReverification()
        assertFalse(reverification.requestVerification(phone))
        assertFalse(reverification.requiresCode(phone))
        reverification.keyRefused(phone)
        assertTrue(reverification.requestVerification(phone))
        assertTrue(reverification.requiresCode(phone))
        assertEquals(IdentityDecision.REPLACE_AFTER_CODE, reverification.decide(TrustEvaluation.IDENTITY_MISMATCH, phone))
        assertEquals("only that device", IdentityDecision.REJECT, reverification.decide(TrustEvaluation.IDENTITY_MISMATCH, other))
        assertEquals(listOf(phone to true), reverification.pending())
    }

    @Test
    fun cancelKeepsTheDeviceRefusedAndNotNowHidesItUntilRefusedAgain() {
        val reverification = IdentityReverification()
        reverification.keyRefused(phone)
        reverification.requestVerification(phone)
        reverification.cancelRequest(phone)
        assertEquals(IdentityDecision.REJECT, reverification.decide(TrustEvaluation.IDENTITY_MISMATCH, phone))
        assertTrue(reverification.canVerify(phone))
        reverification.notNow(phone)
        assertTrue(reverification.pending().isEmpty())
        assertTrue("still possible from Settings", reverification.canVerify(phone))
        reverification.verified(phone)
        reverification.keyRefused(phone)
        assertEquals("a new refusal shows it again", listOf(phone to false), reverification.pending())
    }

    @Test
    fun theDeviceListStatusSaysWhereToVerify() {
        val reverification = IdentityReverification()
        assertEquals(null, reverification.status(phone))
        reverification.refusedByPeer(phone)
        assertEquals(DeviceVerification.VERIFY_ON_PEER, reverification.status(phone))
        assertFalse("a hint from the peer never allows a replacement here", reverification.canVerify(phone))
        reverification.keyRefused(phone)
        assertEquals(DeviceVerification.VERIFY_HERE, reverification.status(phone))
        reverification.verified(phone)
        assertEquals("verified here, still to be verified there", DeviceVerification.VERIFY_ON_PEER, reverification.status(phone))
        reverification.acceptedByPeer(phone)
        assertEquals(null, reverification.status(phone))
        reverification.refusedByPeer(other)
        reverification.forget(other)
        assertEquals(null, reverification.status(other))
    }

    @Test
    fun trustedAndNewPeersAreUnaffected() {
        val reverification = IdentityReverification()
        assertEquals(IdentityDecision.ACCEPT, reverification.decide(TrustEvaluation.TRUSTED, phone))
        assertEquals(IdentityDecision.ACCEPT, reverification.decide(TrustEvaluation.UNKNOWN, phone))
    }

    @Test
    fun verifiedOrForgottenDevicesNeedNothing() {
        val reverification = IdentityReverification()
        reverification.keyRefused(phone)
        reverification.requestVerification(phone)
        reverification.verified(phone)
        assertFalse(reverification.canVerify(phone))
        assertFalse(reverification.requiresCode(phone))
        reverification.keyRefused(other)
        reverification.forget(other)
        assertTrue(reverification.pending().isEmpty())
    }

    @Test
    fun aPeerThatConfirmsFasterThanAPersonCanCompareShowedNoCode() {
        val shown = 1_000L
        assertTrue("an automatic confirm arrives within milliseconds", IdentityReverification.confirmedWithoutComparing(shown, shown + 50))
        assertTrue(IdentityReverification.confirmedWithoutComparing(shown, shown + 1_499))
        assertFalse(IdentityReverification.confirmedWithoutComparing(shown, shown + 1_500))
        assertFalse(IdentityReverification.confirmedWithoutComparing(shown, shown + 20_000))
    }

    @Test
    fun reverifyTravelsOnlyWhenSetAndOlderMessagesStillDecode() {
        val offer = Message(kind = "pairing.offer", sessionId = "s", deviceId = phone, publicKey = "k", reverify = true)
        assertEquals(true, Message.decode(offer.encode()).reverify)
        val plain = Message(kind = "pairing.offer", sessionId = "s", deviceId = phone, publicKey = "k")
        assertFalse("absent unless set", plain.encode().contains("reverify"))
        assertEquals(null, Message.decode(plain.encode()).reverify)
        assertEquals(null, Message.decode("""{"kind":"pairing.answer","sessionId":"s","reverify":false}""").reverify)
    }
}
