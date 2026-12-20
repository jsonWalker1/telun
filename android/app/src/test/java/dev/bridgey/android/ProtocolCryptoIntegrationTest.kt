package dev.bridgey.android

import java.io.File
import java.math.BigInteger
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.KeyPair
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPrivateKeySpec
import java.security.spec.ECPublicKeySpec
import java.util.Base64
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * [Crypto] against `protocol/test-vectors/crypto-v1.properties`, the file the Mac checks too: the BLE link handshake only works
 * while both sides derive the same bytes from it.
 */
class ProtocolCryptoIntegrationTest {
    private val vector: Map<String, String> = File(System.getProperty("bridgey.repoRoot"), "protocol/test-vectors/crypto-v1.properties")
        .readLines()
        .filter { '=' in it }
        .associate { it.substringBefore('=') to it.substringAfter('=') }

    private fun text(name: String) = vector[name] ?: error("Missing test vector property: $name")
    private fun bytes(name: String): ByteArray = Base64.getDecoder().decode(text(name))

    private val curve: ECParameterSpec = AlgorithmParameters.getInstance("EC")
        .apply { init(ECGenParameterSpec("secp256r1")) }
        .getParameterSpec(ECParameterSpec::class.java)

    private fun pair(privateName: String, publicName: String): KeyPair {
        val raw = bytes(publicName)
        val point = ECPoint(BigInteger(1, raw.copyOfRange(1, 33)), BigInteger(1, raw.copyOfRange(33, 65)))
        val factory = KeyFactory.getInstance("EC")
        return KeyPair(
            factory.generatePublic(ECPublicKeySpec(point, curve)),
            factory.generatePrivate(ECPrivateKeySpec(BigInteger(1, bytes(privateName)), curve)),
        )
    }

    @Test
    fun bothSidesDeriveTheVectorKeyAndCode() {
        val session = text("sessionId")
        val fromA = Crypto.pairingMaterial(pair("privateKeyA", "publicKeyA"), text("publicKeyB"), session)
        val fromB = Crypto.pairingMaterial(pair("privateKeyB", "publicKeyB"), text("publicKeyA"), session)
        for (material in listOf(fromA, fromB)) {
            assertArrayEquals(bytes("expectedKey"), material.key)
            assertEquals(text("expectedCode"), material.code)
        }
    }

    @Test
    fun anotherSessionDerivesAnotherKey() {
        val other = Crypto.pairingMaterial(pair("privateKeyA", "publicKeyA"), text("publicKeyB"), "elsewhere")
        assertFalse(bytes("expectedKey").contentEquals(other.key))
    }

    @Test
    fun aPeerKeyThatIsNotAPointIsRefused() {
        val own = pair("privateKeyA", "publicKeyA")
        val encoder = Base64.getEncoder()
        assertThrows(Exception::class.java) { Crypto.pairingMaterial(own, "not base64!", "s") }
        assertThrows(Exception::class.java) { Crypto.pairingMaterial(own, encoder.encodeToString(ByteArray(65) { 4 }), "s") }
        assertThrows(Exception::class.java) { Crypto.pairingMaterial(own, encoder.encodeToString(bytes("publicKeyB").copyOf(40)), "s") }
    }

    @Test
    fun aGeneratedKeyIsEncodedAsAnUncompressedPoint() {
        repeat(20) {
            val raw = Base64.getDecoder().decode(Crypto.encodePublicKey(Crypto.generateKeyPair()))
            assertEquals(65, raw.size)
            assertEquals(4.toByte(), raw[0])
        }
    }

    @Test
    fun aKeyAgreementBetweenTwoGeneratedKeysMatches() {
        val a = Crypto.generateKeyPair()
        val b = Crypto.generateKeyPair()
        val fromA = Crypto.pairingMaterial(a, Crypto.encodePublicKey(b), "link")
        val fromB = Crypto.pairingMaterial(b, Crypto.encodePublicKey(a), "link")
        assertArrayEquals(fromA.key, fromB.key)
        assertEquals(fromA.code, fromB.code)
        assertEquals(6, fromA.code.length)
    }

    @Test
    fun theProofMatchesTheVector() {
        val proof = Crypto.confirmationProof(bytes("expectedKey"), text("sessionId"), text("deviceId"), text("identityKey"))
        assertEquals(text("expectedConfirmationProof"), proof)
    }

    @Test
    fun aProofHoldsOnlyForTheInputsItWasMadeFrom() {
        val key = bytes("expectedKey")
        val (session, device, identity) = Triple(text("sessionId"), text("deviceId"), text("identityKey"))
        val proof = text("expectedConfirmationProof")
        assertTrue(Crypto.verifyConfirmationProof(key, session, device, identity, proof))
        assertFalse(Crypto.verifyConfirmationProof(key, session + "x", device, identity, proof))
        assertFalse(Crypto.verifyConfirmationProof(key, session, device + "x", identity, proof))
        assertFalse(Crypto.verifyConfirmationProof(key, session, device, identity + "x", proof))
        assertFalse(Crypto.verifyConfirmationProof(key.reversedArray(), session, device, identity, proof))
    }

    @Test
    fun aProofThatIsNotBase64NeverMatches() {
        assertFalse(Crypto.verifyConfirmationProof(bytes("expectedKey"), "s", "d", "i", "***"))
    }

    @Test
    fun aSignatureChecksOnlyAgainstItsOwnKeyAndData() {
        val signer = java.security.Signature.getInstance("SHA256withECDSA")
        val pair = Crypto.generateKeyPair()
        signer.initSign(pair.private)
        signer.update("transcript".toByteArray())
        val signature = Base64.getEncoder().encodeToString(signer.sign())
        val identity = Crypto.encodePublicKey(pair)
        assertTrue(Crypto.verifySignature(identity, "transcript".toByteArray(), signature))
        assertFalse(Crypto.verifySignature(identity, "other".toByteArray(), signature))
        assertFalse(Crypto.verifySignature(Crypto.encodePublicKey(Crypto.generateKeyPair()), "transcript".toByteArray(), signature))
        assertFalse(Crypto.verifySignature(identity, "transcript".toByteArray(), "***"))
        assertNotEquals("", signature)
    }

    @Test
    fun aCoordinateIsAlwaysThirtyTwoBytes() {
        assertEquals(32, BigInteger.ONE.toFixedBytes(32).size)
        assertEquals(32, BigInteger.ONE.shiftLeft(255).toFixedBytes(32).size)
        assertArrayEquals(ByteArray(31) + byteArrayOf(5), BigInteger.valueOf(5).toFixedBytes(32))
    }
}
