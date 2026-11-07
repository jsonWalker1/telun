package dev.bridgey.android

import android.security.keystore.KeyProperties
import java.security.KeyPairGenerator
import java.security.Signature
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The parts of the identity backend a JVM can check. Android Keystore itself (generation,
 * persistence, the real security level) only exists on a device: see the hardware checklist in
 * the hardware-backed identity review.
 */
class IdentityKeyTest {
    @Test
    fun securityLevelIsReportedNeverAssumed() {
        val l = IdentitySecurityLevel
        assertEquals(IdentitySecurityLevel.STRONGBOX, l.of(KeyProperties.SECURITY_LEVEL_STRONGBOX, true))
        assertEquals(IdentitySecurityLevel.TRUSTED_ENVIRONMENT, l.of(KeyProperties.SECURITY_LEVEL_TRUSTED_ENVIRONMENT, true))
        assertEquals(IdentitySecurityLevel.UNKNOWN_SECURE, l.of(KeyProperties.SECURITY_LEVEL_UNKNOWN_SECURE, true))
        assertEquals(IdentitySecurityLevel.SOFTWARE, l.of(KeyProperties.SECURITY_LEVEL_SOFTWARE, false))
        assertEquals("an unknown value is not hardware", IdentitySecurityLevel.UNKNOWN, l.of(-2, true))
        assertEquals("an unknown value is not hardware", IdentitySecurityLevel.UNKNOWN, l.of(99, true))
        // Before API 31 only isInsideSecureHardware exists: StrongBox and TEE both read as TEE.
        assertEquals(IdentitySecurityLevel.TRUSTED_ENVIRONMENT, l.of(null, true))
        assertEquals(IdentitySecurityLevel.SOFTWARE, l.of(null, false))
    }

    @Test
    fun onlySecureLevelsCountAsHardwareBacked() {
        assertEquals(
            setOf(IdentitySecurityLevel.STRONGBOX, IdentitySecurityLevel.TRUSTED_ENVIRONMENT, IdentitySecurityLevel.UNKNOWN_SECURE),
            IdentitySecurityLevel.entries.filter { it.hardwareBacked }.toSet(),
        )
    }

    @Test
    fun publicKeyEncodingIsX963AndVerifiesWithTheWireVerifier() {
        // Many keys, so coordinates with leading zero bytes (shorter BigIntegers) are covered too.
        repeat(64) {
            val pair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
            val raw = AndroidKeystoreIdentityKey.x963(pair.public as ECPublicKey)
            assertEquals(65, raw.size)
            assertEquals(4.toByte(), raw[0])
            val data = "bridgey-auth-v1\u0000transcript".toByteArray()
            val der = Signature.getInstance("SHA256withECDSA").apply { initSign(pair.private); update(data) }.sign()
            val identityKey = java.util.Base64.getEncoder().encodeToString(raw)
            val signature = java.util.Base64.getEncoder().encodeToString(der)
            // Exactly what a peer runs on pairing.confirm / ble.answer: unchanged wire format.
            assertTrue(Crypto.verifySignature(identityKey, data, signature))
            assertFalse("wrong data fails", Crypto.verifySignature(identityKey, "other".toByteArray(), signature))
        }
    }
}
