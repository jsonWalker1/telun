package dev.bridgey.android

import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A pin never changes over the network: nothing a peer sends can make this phone prompt for, verify or
 * accept another key for a paired deviceId (security milestone: N1-N3). Mirror of the Mac's tests.
 */
class IdentityTrustTest {
    private val phone = "11111111-1111-4111-8111-111111111111"
    private val other = "22222222-2222-4222-8222-222222222222"

    private fun decide(session: String, confirm: String, evaluation: TrustEvaluation, authenticated: Boolean = true) =
        ConfirmGate.decide(session, confirm, evaluation, authenticated)

    @Test
    fun aTrustedDeviceReconnectsAndALegacyConfirmNeverCreatesAPairing() {
        assertEquals(ConfirmOutcome.ACCEPT, decide(phone, phone, TrustEvaluation.TRUSTED))
        // QR Pairing v1 §8.2: new pairings exist only over QR.
        assertEquals(ConfirmOutcome.REJECT, decide(phone, phone, TrustEvaluation.UNKNOWN))
    }

    @Test
    fun theSameDeviceIdWithAnotherKeyIsBlockedEveryTime() {
        repeat(5) { assertEquals(ConfirmOutcome.BLOCKED, decide(phone, phone, TrustEvaluation.IDENTITY_MISMATCH)) }
    }

    @Test
    fun anUnauthenticatedConfirmRecordsNothing() {
        TrustEvaluation.entries.forEach { assertEquals(ConfirmOutcome.REJECT, decide(phone, phone, it, authenticated = false)) }
    }

    @Test
    fun aConfirmNamingAnotherDeviceCannotBlockOrPinIt() {
        // N2: a session identified as `other` sends a confirm naming the paired phone.
        TrustEvaluation.entries.forEach { assertEquals(ConfirmOutcome.REJECT, decide(other, phone, it)) }
    }

    @Test
    fun aForgetRacingAPairedReconnectNeverPinsTheKeyItPresents() {
        // QR review 2 N1: confirmed automatically as paired, then the user forgot the device.
        assertEquals(ConfirmOutcome.REJECT, ConfirmGate.decide(phone, phone, TrustEvaluation.UNKNOWN, true))
        assertEquals(ConfirmOutcome.ACCEPT, ConfirmGate.decide(phone, phone, TrustEvaluation.TRUSTED, true))
    }

    @Test
    fun olderReverificationFieldsAreNotPartOfTheProtocol() {
        val decoded = Message.decode("""{"kind":"pairing.offer","sessionId":"s","deviceId":"d","publicKey":"k","reverify":true}""")
        assertEquals("pairing.offer", decoded.kind)
        assertFalse(decoded.encode().contains("reverify"))
    }

    @Test
    fun aLostIdentityIsNeverRecreatedSilently() {
        assertEquals(IdentityStart.LOAD, IdentityLifecycle.start(keyPresent = true, hadIdentity = true))
        assertEquals(IdentityStart.LOAD, IdentityLifecycle.start(keyPresent = true, hadIdentity = false))
        assertEquals("first install", IdentityStart.CREATE, IdentityLifecycle.start(keyPresent = false, hadIdentity = false))
        assertEquals("key lost: recovery, not a new key", IdentityStart.LOST, IdentityLifecycle.start(keyPresent = false, hadIdentity = true))
    }

    @Test
    fun aCodeIsShownOnlyWhenThePairingIsNewOnBothDevices() {
        assertEquals(PairingAgreement.NEW_PAIRING, PairingAgreement.decide(pinnedHere = false, peerSaysPaired = false))
        assertEquals(PairingAgreement.RECONNECT, PairingAgreement.decide(pinnedHere = true, peerSaysPaired = true))
        assertEquals(PairingAgreement.FORGOTTEN_THERE, PairingAgreement.decide(pinnedHere = true, peerSaysPaired = false))
        assertEquals(PairingAgreement.STILL_PAIRED_THERE, PairingAgreement.decide(pinnedHere = false, peerSaysPaired = true))
        assertEquals("older builds", PairingAgreement.RECONNECT, PairingAgreement.decide(pinnedHere = true, peerSaysPaired = null))
        assertEquals("older builds", PairingAgreement.NEW_PAIRING, PairingAgreement.decide(pinnedHere = false, peerSaysPaired = null))
    }

    @Test
    fun thePairedDeclarationTravelsOnlyWhenSet() {
        assertFalse(Message(kind = "pairing.offer", sessionId = "s").encode().contains("paired"))
        assertEquals(false, Message.decode(Message(kind = "pairing.offer", sessionId = "s", paired = false).encode()).paired)
        assertEquals(null, Message.decode("{\"kind\":\"pairing.answer\",\"sessionId\":\"s\"}").paired)
    }

    @Test
    fun aVerifiedSessionIsHeldUntilTheDevicesFeatureState() {
        val gate = CompletionGate()
        assertEquals(CompletionGate.Step.HOLD, gate.bothConfirmed())
        assertEquals("not held twice", CompletionGate.Step.NONE, gate.bothConfirmed())
        assertTrue(gate.peerFeatureState())
        assertEquals(CompletionGate.Step.COMPLETE, gate.bothConfirmed())
        assertEquals("completes once", CompletionGate.Step.NONE, gate.bothConfirmed())
    }

    @Test
    fun aFeatureStateBeforeTheHoldIsNotLostAndTheGraceReleasesOnce() {
        val early = CompletionGate()
        assertFalse(early.peerFeatureState())
        assertEquals(CompletionGate.Step.COMPLETE, early.bothConfirmed())
        val late = CompletionGate()
        assertFalse(late.graceExpired())
        assertEquals(CompletionGate.Step.HOLD, late.bothConfirmed())
        assertTrue(late.graceExpired())
        assertFalse(late.graceExpired())
        assertFalse(late.peerFeatureState())
        assertEquals(CompletionGate.Step.COMPLETE, late.bothConfirmed())
    }

    @Test
    fun racingConfirmFeatureStateAndGraceCompleteExactlyOnce() {
        // The user's confirm (IO), the device's feature state (read loop) and the grace (timer) race;
        // whatever the order, the session completes exactly once and is never stuck held.
        repeat(2_000) {
            val gate = CompletionGate()
            val completions = AtomicInteger()
            val start = CountDownLatch(1)
            fun complete() { if (gate.bothConfirmed() == CompletionGate.Step.COMPLETE) completions.incrementAndGet() }
            val threads = listOf(
                Thread { start.await(); complete() },
                Thread { start.await(); if (gate.peerFeatureState()) complete() },
                Thread { start.await(); if (gate.graceExpired()) complete() },
            )
            threads.forEach(Thread::start)
            start.countDown()
            threads.forEach(Thread::join)
            complete() // any later event
            assertEquals(1, completions.get())
            assertFalse(gate.isHolding())
        }
    }
}
