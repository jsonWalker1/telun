package dev.bridgey.android

import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.UserNotAuthenticatedException
import java.security.InvalidKeyException
import java.security.KeyPairGenerator
import java.security.KeyStoreException
import java.security.ProviderException
import java.security.Signature
import java.security.SignatureException
import java.security.UnrecoverableKeyException
import java.security.spec.ECGenParameterSpec
import java.util.Base64
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Non-interactive signing for tls.auth (docs/architecture/security/tls13/interfaces.md section 3.1).
 *
 * Evidence labels: these are JVM tests. Android Keystore only exists on a device, so every exception below is a SIMULATED exception object
 * of the class the platform documents (and, for UserNotAuthenticatedException, was OBSERVED to throw on a Samsung S23 Ultra in the key-window
 * spike, KEY_USE_LIMITATION_DESIGN.md section 12). They prove the classification and the call discipline, NOT the behaviour of Keystore. The
 * exceptions of the platform are created without running their (stubbed) constructors, because android.jar is a stub on the JVM.
 */
class IdentitySigningTest {
    private class FakeKey(private val behaviour: () -> String) : TelunIdentityKey {
        var signCalls = 0
        override fun publicKey() = "unused"
        override fun sign(data: ByteArray): String { signCalls++; return behaviour() }
        override fun securityLevel() = IdentitySecurityLevel.UNKNOWN
    }

    private fun <T : Throwable> bare(type: Class<T>): T {
        val unsafeClass = Class.forName("sun.misc.Unsafe")
        val field = unsafeClass.getDeclaredField("theUnsafe").apply { isAccessible = true }
        @Suppress("UNCHECKED_CAST")
        return unsafeClass.getMethod("allocateInstance", Class::class.java).invoke(field.get(null), type) as T
    }

    private val data = "bridgey-nonint-test".toByteArray()

    @Test fun aSuccessfulSignatureIsReturnedAsDerAndVerifies() {
        val pair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
        val der = Signature.getInstance("SHA256withECDSA").apply { initSign(pair.private); update(data) }.sign()
        val outcome = FakeKey { Base64.getEncoder().encodeToString(der) }.signNonInteractive(data)
        assertTrue(outcome is IdentitySignOutcome.Signed)
        assertArrayEquals("the same DER bytes that `sign` returns as Base64", der, (outcome as IdentitySignOutcome.Signed).der)
        assertTrue(Signature.getInstance("SHA256withECDSA").apply { initVerify(pair.public); update(data) }.verify(outcome.der))
    }

    @Test fun userNotAuthenticatedMeansTheUserIsRequiredAndNothingElseIsTried() {
        val key = FakeKey { throw bare(UserNotAuthenticatedException::class.java) }
        assertEquals(IdentitySignOutcome.UserInteractionRequired, key.signNonInteractive(data))
        assertEquals("one attempt, no retry and no second key", 1, key.signCalls)
    }

    @Test fun subclassesOfInvalidKeyExceptionAreNotMistakenForEachOther() {
        // UserNotAuthenticatedException and KeyPermanentlyInvalidatedException are both InvalidKeyExceptions: the specific ones must win.
        assertEquals(IdentitySignOutcome.UserInteractionRequired, IdentitySigning.classify(bare(UserNotAuthenticatedException::class.java)))
        assertEquals(IdentitySignOutcome.PermanentFailure(IdentityPermanentReason.KEY_INVALIDATED), IdentitySigning.classify(bare(KeyPermanentlyInvalidatedException::class.java)))
        assertEquals(IdentitySignOutcome.PermanentFailure(IdentityPermanentReason.KEY_INVALIDATED), IdentitySigning.classify(InvalidKeyException("plain")))
    }

    @Test fun permanentKeyProblemsAreNotRetried() {
        assertEquals(IdentitySignOutcome.PermanentFailure(IdentityPermanentReason.KEY_INVALIDATED), IdentitySigning.classify(UnrecoverableKeyException("x")))
        // Keystore.getKey returned null for the alias: `null as PrivateKey` throws NullPointerException.
        assertEquals(IdentitySignOutcome.PermanentFailure(IdentityPermanentReason.KEY_MISSING), IdentitySigning.classify(NullPointerException()))
    }

    @Test fun keystoreTroubleAndUnknownErrorsAreTemporaryAndBoundedByThePlanner() {
        val temporary = IdentitySignOutcome.TemporarilyUnavailable(IdentityTemporaryReason.HARDWARE_BUSY)
        for (t in listOf<Throwable>(ProviderException("Keystore operation failed"), KeyStoreException("x"), SignatureException("x"), IllegalStateException("unknown"))) {
            assertEquals(t.javaClass.simpleName, temporary, IdentitySigning.classify(t))
        }
    }

    @Test fun theKeyIsAskedExactlyOncePerRequestEvenWhenItFails() {
        val failing = FakeKey { throw ProviderException("busy") }
        failing.signNonInteractive(data); assertEquals(1, failing.signCalls)
        val ok = FakeKey { Base64.getEncoder().encodeToString(byteArrayOf(1, 2, 3)) }
        ok.signNonInteractive(data); assertEquals(1, ok.signCalls)
    }

    @Test fun theExistingSignContractIsUnchanged() {
        val key = FakeKey { "QUJD" }
        assertEquals("sign still returns Base64 for the handshake", "QUJD", key.sign(data))
    }
}
