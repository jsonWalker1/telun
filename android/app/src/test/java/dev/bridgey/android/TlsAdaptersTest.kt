package dev.bridgey.android

import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.UserNotAuthenticatedException
import android.content.SharedPreferences
import dev.bridgey.core.tlsauth.LocalReason
import dev.bridgey.core.tlsauth.PermanentKeyReason
import dev.bridgey.core.tlsauth.PermanentReason
import dev.bridgey.core.tlsauth.PinLookup
import dev.bridgey.core.tlsauth.RevocationStatus
import dev.bridgey.core.tlsauth.TlsAuthFailure
import dev.bridgey.core.tlsauth.TransientReason
import dev.bridgey.core.tlsauth.SignInteraction
import dev.bridgey.core.tlsauth.SignOutcome
import dev.bridgey.core.tlsauth.TemporaryKeyReason
import java.security.KeyPairGenerator
import java.security.Signature
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.util.Base64
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * C2.1: the TLS auth ports over the real AndroidTrustRegistry, RevocationLedger and TelunIdentityKey.signNonInteractive. Android Keystore only exists on a device,
 * so the signer tests drive the REAL classification (IdentitySigning.classify) with simulated exception objects of the documented classes: they prove the mapping
 * and the call discipline, not Keystore behaviour (as IdentitySigningTest says).
 */
class TlsAdaptersTest {
    private val mac = "abcdefab-1111-4aaa-8bbb-cccccccccccc"
    private val ecKey = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
    private val x963 = AndroidKeystoreIdentityKey.x963(ecKey.public as ECPublicKey)
    private val validKey = Base64.getEncoder().encodeToString(x963)

    private class Env {
        val trustPrefs = InMemoryPreferences()
        val ledger = RevocationLedger(InMemoryPreferences())
        val trust = AndroidTrustRegistry(trustPrefs, ledger)
        val pins = TlsPinDirectory(trust, ledger)
        val revocations = TlsRevocationView(ledger)
    }

    // MARK: TlsPinDirectory

    @Test fun aPinnedDeviceYieldsTheExactStoredKeyAndId() {
        val e = Env(); e.trust.save(mac, "Mac", validKey)
        val peer = e.pins.pinnedPeer(mac)!!
        assertEquals(mac, peer.deviceId)
        assertArrayEquals(x963, peer.identityKey)
    }

    @Test fun anUnpinnedDeviceHasNoPin() = assertNull(Env().pins.pinnedPeer(mac))

    @Test fun anotherSpellingOfTheSameUuidIsNotFound() {
        val e = Env(); e.trust.save(mac, "Mac", validKey)
        assertNull("the lookup is byte-exact, never by UUID value", e.pins.pinnedPeer(mac.uppercase()))
    }

    @Test fun aMalformedStoredKeyIsNeverRepairedOrAccepted() {
        val offCurve = byteArrayOf(4) + ByteArray(64) { 1 }
        val flipped = x963.copyOf().also { it[64] = (it[64].toInt() xor 1).toByte() }
        val cases = mapOf(
            "not base64" to "###",
            "whitespace around a valid encoding" to " $validKey\n",
            "missing padding" to validKey.trimEnd('='),
            "empty" to "",
            "64 bytes" to Base64.getEncoder().encodeToString(x963.copyOfRange(1, 65)),
            "66 bytes" to Base64.getEncoder().encodeToString(x963 + byteArrayOf(0)),
            "compressed point" to Base64.getEncoder().encodeToString(byteArrayOf(2) + x963.copyOfRange(1, 33)),
            "wrong prefix byte" to Base64.getEncoder().encodeToString(byteArrayOf(2) + x963.copyOfRange(1, 65)),
            "65 bytes that are not on the curve" to Base64.getEncoder().encodeToString(offCurve),
            "a real point with one bit of y flipped" to Base64.getEncoder().encodeToString(flipped),
        )
        for ((name, stored) in cases) {
            val e = Env(); e.trust.save(mac, "Mac", stored)
            assertNull(name, e.pins.pinnedPeer(mac))
        }
    }

    @Test fun aDeviceWhoseForgetIsPendingHasNoPinAndNoCachedAnswer() {
        val e = Env(); e.trust.save(mac, "Mac", validKey)
        assertNotNull(e.pins.pinnedPeer(mac))
        assertTrue(e.ledger.begin(mac))
        assertNull("the same adapter instance answers for the state now", e.pins.pinnedPeer(mac))
        assertTrue(e.revocations.isRevocationPending(mac))
    }

    // MARK: TlsRevocationView

    @Test fun noLedgerEntryMeansNothingIsPending() = assertFalse(Env().revocations.isRevocationPending(mac))

    @Test fun aPendingEntryBlocksThatDeviceOnlyAndByUuidValue() {
        val e = Env(); assertTrue(e.ledger.begin(mac))
        assertTrue(e.revocations.isRevocationPending(mac))
        assertTrue("recorded by UUID value, like Forget", e.revocations.isRevocationPending(mac.uppercase()))
        assertFalse(e.revocations.isRevocationPending("22222222-2222-4222-8222-222222222222"))
    }

    @Test fun theViewIsReadEveryTimeAndNeverCached() {
        val e = Env()
        assertFalse(e.revocations.isRevocationPending(mac))
        e.ledger.begin(mac)
        assertTrue(e.revocations.isRevocationPending(mac))
        e.ledger.complete(mac)
        assertFalse(e.revocations.isRevocationPending(mac))
    }

    // MARK: CR-2: the store that cannot answer is not the same as a store that says no

    private fun unreadableLedger() = RevocationLedger(object : SharedPreferences by InMemoryPreferences() { override fun getAll(): MutableMap<String, *> = throw IllegalStateException("corrupt xml") }, InMemoryPreferences())
    private fun lostLedger(): RevocationLedger {
        val prefs = InMemoryPreferences(); val ledger = RevocationLedger(prefs, InMemoryPreferences()); ledger.state()
        prefs.edit().putString("ledger.sentinel", "v2").commit()                  // evidence of damage, not a failed read
        return ledger
    }
    private fun viewsOf(ledger: RevocationLedger): Pair<TlsPinDirectory, TlsRevocationView> = TlsPinDirectory(AndroidTrustRegistry(InMemoryPreferences(), ledger), ledger) to TlsRevocationView(ledger)

    @Test fun aLedgerThatCouldNotBeReadIsUnavailableNotAbsentNorPending() {
        val (pins, view) = viewsOf(unreadableLedger())
        assertTrue(pins.lookup(mac) === PinLookup.Unavailable); assertEquals(RevocationStatus.Unavailable, view.status(mac))
        assertTrue("the Boolean form fails closed", view.isRevocationPending(mac)); assertNull(pins.pinnedPeer(mac))
    }

    @Test fun aLedgerThatIsKnownToBeLostKeepsItsRecoverySemantics() {
        val (pins, view) = viewsOf(lostLedger())
        assertTrue("the ledger is lost: no pin is exposed", pins.lookup(mac) === PinLookup.Absent); assertEquals(RevocationStatus.Pending, view.status(mac))
    }

    @Test fun aGenuineAbsenceAndAPendingForgetAreNotUnavailable() {
        val e = Env()
        assertTrue(e.pins.lookup(mac) === PinLookup.Absent); assertEquals(RevocationStatus.Clear, e.revocations.status(mac))
        e.trust.save(mac, "Mac", validKey); assertTrue(e.pins.lookup(mac) is PinLookup.Pinned)
        e.ledger.begin(mac)
        assertTrue(e.pins.lookup(mac) === PinLookup.Absent); assertEquals(RevocationStatus.Pending, e.revocations.status(mac))
    }

    @Test fun theProductionAdaptersDeclareThatTheyReportUnavailability() {
        val e = Env()
        assertTrue(e.pins.reportsStoreUnavailability); assertTrue(e.revocations.reportsStoreUnavailability)
        for (c in listOf(TlsPinDirectory::class.java to "lookup", TlsRevocationView::class.java to "status"))
            assertTrue("${c.first.simpleName} overrides ${c.second}", c.first.declaredMethods.any { it.name == c.second })
    }

    @Test fun storeUnavailableIsTransientAndNoPinAndRevokedStayPermanent() {
        val unavailable = TlsAuthFailure.Transient(TransientReason.STORE_UNAVAILABLE)
        for (end in listOf(TlsAttemptEnd.of(TlsEnd.STORE_UNAVAILABLE), TlsAttemptEnd.of(unavailable), TlsAttemptEnd.of(LocalReason.STORE_UNAVAILABLE))) assertEquals(TlsFailureClass.TRANSIENT, end.failureClass)
        assertEquals(unavailable, TlsAttemptEnd.of(TlsEnd.STORE_UNAVAILABLE).planner); assertEquals(unavailable, TlsAttemptEnd.of(LocalReason.STORE_UNAVAILABLE).planner)
        for (end in listOf(TlsAttemptEnd.of(TlsEnd.NO_PIN), TlsAttemptEnd.of(TlsEnd.REVOKED), TlsAttemptEnd.of(LocalReason.UNPINNED_DIALER), TlsAttemptEnd.of(LocalReason.REVOKED),
            TlsAttemptEnd.of(TlsAuthFailure.Permanent(PermanentReason.NO_PIN)), TlsAttemptEnd.of(TlsAuthFailure.Permanent(PermanentReason.REVOCATION_PENDING)))) assertEquals(TlsFailureClass.PERMANENT, end.failureClass)
    }

    // MARK: TlsIdentitySigner

    private class FakeKey(private val publicKey: String, private val behaviour: () -> String) : TelunIdentityKey {
        var signCalls = 0
        override fun publicKey() = publicKey
        override fun sign(data: ByteArray): String { signCalls++; return behaviour() }
        override fun securityLevel() = IdentitySecurityLevel.UNKNOWN
    }

    private fun <T : Throwable> bare(type: Class<T>): T {
        val unsafeClass = Class.forName("sun.misc.Unsafe")
        val field = unsafeClass.getDeclaredField("theUnsafe").apply { isAccessible = true }
        @Suppress("UNCHECKED_CAST")
        return unsafeClass.getMethod("allocateInstance", Class::class.java).invoke(field.get(null), type) as T
    }

    private val message = "tls-auth-context".toByteArray()
    private fun signerOf(key: TelunIdentityKey): TlsIdentitySigner? = TlsIdentitySigner.create(TlsIdentityLifecycle({ IdentityReads.of(key) }, { it() }, null), key)

    @Test fun aRealSignatureIsReturnedAsDerForTheAdvertisedPublicKey() {
        val der = Signature.getInstance("SHA256withECDSA").apply { initSign(ecKey.private); update(message) }.sign()
        val signer = signerOf(FakeKey(validKey) { Base64.getEncoder().encodeToString(der) })!!
        assertArrayEquals(x963, signer.publicKey)
        val outcome = signer.sign(message, SignInteraction.FORBIDDEN) as SignOutcome.Signed
        assertArrayEquals(der, outcome.der)
        assertTrue(Signature.getInstance("SHA256withECDSA").apply { initVerify(ecKey.public); update(message) }.verify(outcome.der))
    }

    @Test fun userNotAuthenticatedIsUserInteractionRequired() {
        val key = FakeKey(validKey) { throw bare(UserNotAuthenticatedException::class.java) }
        assertEquals(SignOutcome.UserInteractionRequired, signerOf(key)!!.sign(message, SignInteraction.FORBIDDEN))
        assertEquals("one attempt, no retry", 1, key.signCalls)
    }

    @Test fun aMissingAliasAndAnInvalidatedKeyArePermanent() {
        val missing = FakeKey(validKey) { throw NullPointerException() }
        assertEquals(SignOutcome.PermanentFailure(PermanentKeyReason.KEY_MISSING), signerOf(missing)!!.sign(message, SignInteraction.FORBIDDEN))
        val invalidated = FakeKey(validKey) { throw bare(KeyPermanentlyInvalidatedException::class.java) }
        assertEquals(SignOutcome.PermanentFailure(PermanentKeyReason.KEY_INVALIDATED), signerOf(invalidated)!!.sign(message, SignInteraction.FORBIDDEN))
    }

    @Test fun anUnknownFailureIsTemporaryNeverPermanent() {
        val key = FakeKey(validKey) { throw IllegalStateException("keystore busy") }
        assertEquals(SignOutcome.TemporarilyUnavailable(TemporaryKeyReason.HARDWARE_BUSY), signerOf(key)!!.sign(message, SignInteraction.FORBIDDEN))
    }

    @Test fun everyExistingOutcomeMapsToExactlyOneCoreOutcome() {
        assertEquals(SignOutcome.UserInteractionRequired, TlsIdentitySigner.map(IdentitySignOutcome.UserInteractionRequired))
        assertEquals(
            listOf(TemporaryKeyReason.KEY_STORE_LOCKED, TemporaryKeyReason.HARDWARE_BUSY, TemporaryKeyReason.NOT_YET_AVAILABLE).map(SignOutcome::TemporarilyUnavailable),
            IdentityTemporaryReason.values().map { TlsIdentitySigner.map(IdentitySignOutcome.TemporarilyUnavailable(it)) },
        )
        assertEquals(
            listOf(PermanentKeyReason.KEY_MISSING, PermanentKeyReason.KEY_INVALIDATED, PermanentKeyReason.SIGNATURE_ERROR).map(SignOutcome::PermanentFailure),
            IdentityPermanentReason.values().map { TlsIdentitySigner.map(IdentitySignOutcome.PermanentFailure(it)) },
        )
        assertArrayEquals(byteArrayOf(1, 2), (TlsIdentitySigner.map(IdentitySignOutcome.Signed(byteArrayOf(1, 2))) as SignOutcome.Signed).der)
    }

    @Test fun anInteractiveRequestIsRefusedWithoutTouchingTheKey() {
        val key = FakeKey(validKey) { "AA==" }
        assertEquals(SignOutcome.UserInteractionRequired, signerOf(key)!!.sign(message, SignInteraction.ALLOWED))
        assertEquals("never converted into a non-interactive signature", 0, key.signCalls)
    }

    @Test fun aKeyWithoutAUsablePublicKeyHasNoSigner() {
        class Throwing : TelunIdentityKey {
            override fun publicKey(): String = throw NullPointerException("no certificate")
            override fun sign(data: ByteArray) = ""
            override fun securityLevel() = IdentitySecurityLevel.UNKNOWN
        }
        assertNull("the Keystore cannot answer", signerOf(Throwing()))
        assertNull(signerOf(FakeKey("###") { "" }))
        assertNull(signerOf(FakeKey(Base64.getEncoder().encodeToString(byteArrayOf(4) + ByteArray(64) { 1 })) { "" }))
    }
}
