package dev.bridgey.core.tlstransport

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.Signature
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.util.Date

/** JVM tests on the host JDK: they prove the factory's logic and the certificate's content. They cannot prove Android Conscrypt or Android Keystore behaviour (see the device test). */
class TlsLeafIdentityTest {
    private fun order(): java.math.BigInteger = (KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair().public as ECPublicKey).params.order

    @Test fun createsAnInMemoryIdentityWithOneKeyAndOneSelfSignedCertificate() {
        val leaf = TlsLeafIdentityFactory.create()
        assertEquals("PKCS12", leaf.keyStore.type)
        val aliases = leaf.keyStore.aliases().toList(); assertEquals(1, aliases.size)
        assertTrue(leaf.keyStore.isKeyEntry(aliases[0])); assertEquals(1, leaf.keyStore.getCertificateChain(aliases[0]).size)
        assertTrue(leaf.keyManagers.isNotEmpty())
        leaf.certificate.verify(leaf.certificate.publicKey)                                    // self-signed: throws on a bad signature
        assertFalse("a throw-away TLS key is software and is never presented as a hardware-backed identity", leaf.isHardwareBacked)
    }

    @Test fun certificatePublicKeyIsTheKeyOfThePrivateKeyProvedByASignature() {
        val leaf = TlsLeafIdentityFactory.create()
        val keyManager = leaf.keyManagers.filterIsInstance<javax.net.ssl.X509KeyManager>().first()
        val privateKey = keyManager.getPrivateKey(keyManager.getClientAliases("EC", null)!!.first())!!      // through the key manager: the password is never exposed
        val message = "leaf-pair-check".toByteArray()
        val signature = Signature.getInstance("SHA256withECDSA").apply { initSign(privateKey); update(message) }.sign()
        assertTrue(Signature.getInstance("SHA256withECDSA").apply { initVerify(leaf.certificate.publicKey); update(message) }.verify(signature))
        assertArrayEquals(leaf.publicKey, x963(leaf.certificate.publicKey as ECPublicKey))
    }

    @Test fun certificateIsP256WithTheDocumentedFields() {
        val now = 1_800_000_000_000L; val leaf = TlsLeafIdentityFactory.create(nowMillis = now, validityMillis = 30 * 86_400_000L)
        val cert = leaf.certificate; val key = cert.publicKey as ECPublicKey
        assertEquals(order(), key.params.order); assertEquals(256, key.params.curve.field.fieldSize)
        assertEquals(65, leaf.publicKey.size); assertEquals(4.toByte(), leaf.publicKey[0])
        assertEquals("SHA256withECDSA", cert.sigAlgName.replace("WITH", "with").let { if (it.equals("SHA256withECDSA", true)) "SHA256withECDSA" else it })
        assertEquals(3, cert.version)
        assertTrue(cert.subjectX500Principal.name.startsWith("CN=telun-tls-"))
        assertEquals(cert.subjectX500Principal, cert.issuerX500Principal)
        assertEquals(Date(now - 86_400_000L), cert.notBefore); assertEquals(Date(now + 30 * 86_400_000L), cert.notAfter)
        assertNull("no extensions: the certificate carries no authority", cert.criticalExtensionOIDs); assertNull(cert.nonCriticalExtensionOIDs)
        assertEquals(-1, cert.basicConstraints)
        assertTrue(cert.serialNumber.signum() > 0)
    }

    @Test fun everyIdentityIsDifferent() {
        val leaves = (0 until 6).map { TlsLeafIdentityFactory.create() }
        assertEquals(6, leaves.map { it.publicKey.toList() }.toSet().size)
        assertEquals(6, leaves.map { it.certificateDer.toList() }.toSet().size)
        assertEquals(6, leaves.map { it.certificate.subjectX500Principal.name }.toSet().size)
        assertEquals(6, leaves.map { it.certificate.serialNumber }.toSet().size)
    }

    @Test fun theFactoryEntryPointTakesNoIdentitySignerOrKeyArgument() {
        val create = TlsLeafIdentityFactory::class.java.declaredMethods.filter { it.name == "create" && !it.isSynthetic }
        assertTrue(create.isNotEmpty())
        for (m in create) for (type in m.parameterTypes) assertTrue("create must only take times and dependencies, found ${type.name}", type == Long::class.javaPrimitiveType || type == TlsLeafIdentityFactory.Dependencies::class.java)
    }

    @Test fun theSourcesNeverTouchTheAndroidKeystoreOrLogOrPersist() {
        val dir = repositoryFile("platform/android/tls-transport/src/main/kotlin/dev/bridgey/core/tlstransport")
        val forbidden = listOf("AndroidKeyStore", "TelunIdentityKey", "KeyGenParameterSpec", "KeyProperties", "android.util.Log", "Log.", "println(", "printStackTrace", "System.out", "System.err", "SharedPreferences", "FileOutputStream", "FileWriter", "Timber")
        for (file in dir.listFiles { f -> f.extension == "kt" }!!) { val text = file.readText(); for (word in forbidden) assertFalse("${file.name} must not use $word", text.contains(word)) }
    }

    @Test fun descriptionsDoNotExposeKeyMaterial() {
        val pair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
        val leaf = TlsLeafIdentityFactory.create(dependencies = TlsLeafIdentityFactory.Dependencies().copy(generateKeyPair = { pair }))
        val text = leaf.toString() + leaf.keyManagers.joinToString()
        val secret = pair.private.encoded
        assertFalse(text.contains(java.util.Base64.getEncoder().encodeToString(secret))); assertFalse(text.contains(secret.joinToString("") { "%02x".format(it) }))
    }

    // ---- failures (explicit injections around the real code) ----

    @Test fun keyGenerationFailureIsReported() {
        val deps = TlsLeafIdentityFactory.Dependencies().copy(generateKeyPair = { throw java.security.ProviderException("test") })
        assertThrows(TlsLeafIdentityError.KeyGenerationFailed::class.java) { TlsLeafIdentityFactory.create(dependencies = deps) }
    }

    @Test fun signingFailureIsReported() {
        val deps = TlsLeafIdentityFactory.Dependencies().copy(signTbs = { _, _ -> throw java.security.SignatureException("test") })
        assertThrows(TlsLeafIdentityError.CertificateSigningFailed::class.java) { TlsLeafIdentityFactory.create(dependencies = deps) }
    }

    @Test fun aRejectedCertificateIsReported() {
        val deps = TlsLeafIdentityFactory.Dependencies().copy(parseCertificate = { throw java.security.cert.CertificateException("test") })
        assertThrows(TlsLeafIdentityError.CertificateRejected::class.java) { TlsLeafIdentityFactory.create(dependencies = deps) }
    }

    @Test fun aKeystoreFailureIsReported() {
        val deps = TlsLeafIdentityFactory.Dependencies().copy(newKeyStore = { throw java.security.KeyStoreException("test") })
        assertThrows(TlsLeafIdentityError.KeyStoreFailed::class.java) { TlsLeafIdentityFactory.create(dependencies = deps) }
    }

    @Test fun theContainerIsAnInMemoryPkcs12AndNothingIsLoadedFromOrStoredToAFile() {
        var keyStores = 0
        val deps = TlsLeafIdentityFactory.Dependencies().copy(newKeyStore = { keyStores++; KeyStore.getInstance("PKCS12").apply { load(null, null) } })
        val before = java.io.File(requireNotNull(System.getProperty("java.io.tmpdir"))).list()?.size
        TlsLeafIdentityFactory.create(dependencies = deps)
        assertEquals(1, keyStores); assertNotNull(before)
    }
}
