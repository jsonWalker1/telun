package dev.bridgey.core.tlstransport

import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.SecureRandom
import java.security.Signature
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.util.Base64
import java.util.Date
import javax.net.ssl.KeyManager
import javax.net.ssl.KeyManagerFactory

// A THROW-AWAY TLS LEAF IDENTITY (interfaces.md section 15). A fresh P-256 software key and a self-signed certificate that exist only in this process, in an
// in-memory PKCS#12 KeyStore. They carry no authority: the verify policy accepts any certificate, and the device is authenticated afterwards by tls.auth with the
// long-term identity key. This file has no argument, import or call that touches that long-term key, the platform key store or any persistent store.

sealed class TlsLeafIdentityError(message: String) : Exception(message) {
    object KeyGenerationFailed : TlsLeafIdentityError("leaf key generation failed")
    object CertificateSigningFailed : TlsLeafIdentityError("leaf certificate signing failed")
    object CertificateRejected : TlsLeafIdentityError("the platform rejected the leaf certificate")
    object KeyStoreFailed : TlsLeafIdentityError("the in-memory key store failed")
}

class TlsLeafIdentity internal constructor(
    val keyStore: KeyStore,
    val keyManagers: Array<KeyManager>,
    val certificate: X509Certificate,
    val certificateDer: ByteArray,
    /** The leaf's public key as an uncompressed X9.63 point: what the peer sees, and what tls.auth binds into the signed context. */
    val publicKey: ByteArray,
    val notBefore: Date,
    val notAfter: Date,
) {
    /** Always false: a throw-away TLS key is a software key and is never presented as a hardware-backed device identity. */
    val isHardwareBacked: Boolean get() = false
    override fun toString() = "TlsLeafIdentity(software, in memory)"
}

object TlsLeafIdentityFactory {
    /** The pieces around the real work, replaceable in tests to inject failures. The defaults are the real implementation. */
    data class Dependencies(
        val generateKeyPair: () -> KeyPair = { KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair() }, // the default provider: a software key, never one held by the platform key store
        val signTbs: (PrivateKey, ByteArray) -> ByteArray = { key, tbs -> Signature.getInstance("SHA256withECDSA").apply { initSign(key); update(tbs) }.sign() },
        val parseCertificate: (ByteArray) -> X509Certificate = { CertificateFactory.getInstance("X.509").generateCertificate(it.inputStream()) as X509Certificate },
        val newKeyStore: () -> KeyStore = { KeyStore.getInstance("PKCS12").apply { load(null, null) } },
        val random: (Int) -> ByteArray = { n -> ByteArray(n).also { SecureRandom().nextBytes(it) } },
    )

    private val ecdsaWithSha256 = Der.sequence(Der.oid(0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02))
    private val spkiHeader = Der.sequence(Der.oid(0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01), Der.oid(0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07))

    /** A new identity. Never reads or writes a platform key store; the container password is random per identity and never leaves this function. */
    fun create(nowMillis: Long = System.currentTimeMillis(), validityMillis: Long = 30 * 86_400_000L, dependencies: Dependencies = Dependencies()): TlsLeafIdentity {
        val pair = try { dependencies.generateKeyPair() } catch (e: Exception) { throw TlsLeafIdentityError.KeyGenerationFailed }
        val publicKey = x963(pair.public as ECPublicKey)
        val notBefore = nowMillis - 86_400_000L; val notAfter = nowMillis + validityMillis
        val der = buildCertificate(pair, publicKey, notBefore, notAfter, dependencies)
        val certificate = try { dependencies.parseCertificate(der) } catch (e: Exception) { throw TlsLeafIdentityError.CertificateRejected }
        val password = Base64.getEncoder().encodeToString(dependencies.random(24)).toCharArray()
        try {
            val store = dependencies.newKeyStore().also { it.setKeyEntry("leaf", pair.private, password, arrayOf(certificate)) }
            val kmf = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply { init(store, password) }
            return TlsLeafIdentity(store, kmf.keyManagers, certificate, der, publicKey, Date(notBefore), Date(notAfter))
        } catch (e: Exception) { throw TlsLeafIdentityError.KeyStoreFailed }
    }

    private fun buildCertificate(pair: KeyPair, publicKey: ByteArray, notBefore: Long, notAfter: Long, dependencies: Dependencies): ByteArray {
        val serial = dependencies.random(8).also { it[0] = (it[0].toInt() and 0x7F).toByte(); if (it.all { b -> b.toInt() == 0 }) it[0] = 1 }
        val suffix = dependencies.random(4).joinToString("") { "%02x".format(it) }
        val name = Der.sequence(Der.set(Der.sequence(Der.oid(0x55, 0x04, 0x03), Der.utf8String("telun-tls-$suffix"))))
        val tbs = Der.sequence(Der.contextExplicit(0, Der.integer(2)), Der.integer(serial), ecdsaWithSha256, name,
            Der.sequence(Der.time(notBefore), Der.time(notAfter)), name, Der.sequence(spkiHeader, Der.bitString(publicKey)))
        val signature = try { dependencies.signTbs(pair.private, tbs) } catch (e: Exception) { throw TlsLeafIdentityError.CertificateSigningFailed }
        return Der.sequence(tbs, ecdsaWithSha256, Der.bitString(signature))
    }
}

private fun pad32(b: java.math.BigInteger): ByteArray { val r = b.toByteArray().dropWhile { it.toInt() == 0 }.toByteArray(); return ByteArray(32 - r.size) + r }
internal fun x963(key: ECPublicKey): ByteArray = byteArrayOf(4) + pad32(key.w.affineX) + pad32(key.w.affineY)
