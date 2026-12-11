package dev.bridgey.core.tlstransport

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.bridgey.android.AndroidKeystoreIdentityKey
import dev.bridgey.android.IdentitySecurityLevel
import dev.bridgey.android.IdentitySignOutcome
import dev.bridgey.android.IdentitySigning
import dev.bridgey.android.TelunIdentityKey
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeNoException
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.Signature
import java.security.spec.ECGenParameterSpec
import java.util.Base64

/**
 * DEVICE TEST of the production identity class (`dev.bridgey.android.IdentityKey.kt`, compiled into this test application): non-interactive signing on the real
 * Android Keystore. SAFETY: the Android Keystore is isolated per application. These tests create keys only in the Keystore of the TEST application
 * (dev.bridgey.core.tlstransport.test) under the production alias and a test alias, and delete both afterwards; the installed Telun and its identity are a different
 * application and are not visible, not read and not changed.
 */
@RunWith(AndroidJUnit4::class)
class DeviceIdentityTest {
    private val productionAlias = "bridgey.identity.p256.v1"
    private val authAlias = "tlstransport.test.auth-bound"
    private val store: KeyStore get() = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    private val data = "bridgey-nonint-device-test".toByteArray()

    @Before fun clean() { for (alias in listOf(productionAlias, authAlias)) if (store.containsAlias(alias)) store.deleteEntry(alias) }
    @After fun cleanUp() = clean()

    @Test fun theProductionIdentityKeySignsNonInteractivelyOnTheRealKeystoreAndAddsNoOtherAlias() {
        assertEquals("the test application starts with an empty Keystore namespace", emptyList<String>(), store.aliases().toList())
        val key = AndroidKeystoreIdentityKey.open(hadIdentity = false) ?: throw AssertionError("a new identity must be created in the test application's own Keystore")
        assertEquals("exactly the production alias exists, in the test application's namespace only", listOf(productionAlias), store.aliases().toList())
        val outcome = key.signNonInteractive(data)
        assertTrue("expected a signature, got $outcome", outcome is IdentitySignOutcome.Signed)
        val publicKey = java.security.KeyFactory.getInstance("EC").generatePublic(java.security.spec.X509EncodedKeySpec(spkiHeader + Base64.getDecoder().decode(key.publicKey())))
        assertTrue(Signature.getInstance("SHA256withECDSA").apply { initVerify(publicKey); update(data) }.verify((outcome as IdentitySignOutcome.Signed).der))
        assertEquals("signing creates no alias", listOf(productionAlias), store.aliases().toList())
        // Reported, never assumed (the level of this phone's Keystore):
        assertTrue("security level ${key.securityLevel()}", key.securityLevel() != IdentitySecurityLevel.UNKNOWN)
    }

    @Test fun aKeyThatNeedsTheUserIsRefusedByTheRealKeystoreAndClassifiedAsUserInteractionRequired() {
        try {
            KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, "AndroidKeyStore").apply {
                initialize(KeyGenParameterSpec.Builder(authAlias, KeyProperties.PURPOSE_SIGN).setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
                    .setDigests(KeyProperties.DIGEST_SHA256).setUserAuthenticationRequired(true)
                    .setUserAuthenticationParameters(60, KeyProperties.AUTH_DEVICE_CREDENTIAL or KeyProperties.AUTH_BIOMETRIC_STRONG).build())
            }.generateKeyPair()
        } catch (e: Exception) { assumeNoException("this phone cannot create an authentication-bound key (no secure lock screen?): the test is SKIPPED, not passed", e) }
        val authBound = object : TelunIdentityKey {
            override fun publicKey() = "unused"
            override fun securityLevel() = IdentitySecurityLevel.UNKNOWN
            override fun sign(data: ByteArray): String {
                val key = store.getKey(authAlias, null) as PrivateKey
                return Base64.getEncoder().encodeToString(Signature.getInstance("SHA256withECDSA").apply { initSign(key); update(data) }.sign())
            }
        }
        // No authentication happened in this test application: the Keystore itself must throw, and the classification must call it a request for the user.
        assertEquals(IdentitySignOutcome.UserInteractionRequired, authBound.signNonInteractive(data))
    }

    @Test fun anAliasThatDoesNotExistIsAPermanentKeyMissing() {
        val missing = object : TelunIdentityKey {
            override fun publicKey() = "unused"
            override fun securityLevel() = IdentitySecurityLevel.UNKNOWN
            override fun sign(data: ByteArray): String { val key = store.getKey("tlstransport.test.no-such-alias", null) as PrivateKey; return key.toString() }
        }
        val outcome = IdentitySigning.sign(missing, data)
        assertTrue("a missing alias is observed as: $outcome", outcome is IdentitySignOutcome.PermanentFailure)
    }

    private val spkiHeader = byteArrayOf(0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2A, 0x86.toByte(), 0x48, 0xCE.toByte(), 0x3D, 0x02, 0x01, 0x06, 0x08, 0x2A, 0x86.toByte(), 0x48, 0xCE.toByte(), 0x3D, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00)
}
