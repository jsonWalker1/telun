package dev.bridgey.android

import java.io.File
import java.math.BigInteger
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.KeyPair
import java.security.SecureRandom
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPrivateKeySpec
import java.security.spec.ECPublicKeySpec
import java.util.Base64
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * M2.4-U1: the real phone state machine (QrPairingInitiator) replayed through the whole handshake M1 to M6 with the
 * fixed values of protocol/test-vectors/qr-pairing-v1.json, which an independent Python reference produced (its
 * output was verified to equal the committed file). Every comparison below is against a value of that reference,
 * except where a comment says CONSISTENCY. The reference's identity signatures use a fixed nonce, so the signing
 * closure acts as an oracle: it checks that the state machine hands it exactly the reference's signature input and
 * answers with the reference's signature.
 */
class QrPairingVectorReplayTest {
    private val json = JSONObject(File(System.getProperty("bridgey.repoRoot"), "protocol/test-vectors/qr-pairing-v1.json").readText())
    private val inputs = json.getJSONObject("inputs")
    private val expected = json.getJSONObject("expected")

    private fun input(key: String): ByteArray = Base64.getDecoder().decode(inputs.getString(key))
    private fun data(key: String): ByteArray = Base64.getDecoder().decode(expected.getString(key))
    private fun text(key: String): String = expected.getString(key)

    private val curve: ECParameterSpec = AlgorithmParameters.getInstance("EC")
        .apply { init(ECGenParameterSpec("secp256r1")) }.getParameterSpec(ECParameterSpec::class.java)

    /** The reference's fixed ephemeral key pair from its raw private scalar and its X9.63 public point. */
    private fun ephemeralPair(): KeyPair {
        val factory = KeyFactory.getInstance("EC")
        val publicPoint = data("phoneEphemeralKey")
        return KeyPair(
            factory.generatePublic(ECPublicKeySpec(ECPoint(BigInteger(1, publicPoint.copyOfRange(1, 33)), BigInteger(1, publicPoint.copyOfRange(33, 65))), curve)),
            factory.generatePrivate(ECPrivateKeySpec(BigInteger(1, input("phoneEphemeralPrivate")), curve)),
        )
    }

    private class Run(val phone: QrPairingInitiator, val signInputs: MutableList<ByteArray>)

    private fun phone(): Run {
        val payload = (QrPairingV1.scan(text("uri")) as QrPairingV1.ScanResult.Code).payload
        val signInputs = mutableListOf<ByteArray>()
        val sign: (ByteArray) -> ByteArray? = { data -> signInputs += data; input("phoneSignature") }
        val phone = QrPairingInitiator(
            payload, QrScanMode.New, inputs.getString("phoneDeviceId"), inputs.getString("phoneName"), input("phoneIdentityKey"), sign,
            pinned = { null },
            fresh = QrInitiatorValues(inputs.getString("hsid"), ephemeralPair(), input("phoneNonce")),
        )
        return Run(phone, signInputs)
    }

    private val hsid get() = inputs.getString("hsid")
    private fun m2() = QrPairingMessage.Response(hsid, data("macEphemeralKey"), input("macNonce"))
    private fun m3(record: ByteArray = data("macAuthRecord")) = QrPairingMessage.MacAuth(hsid, record)
    private fun m5(mac: ByteArray = data("doneMac")) = QrPairingMessage.Done(hsid, mac)

    @Test
    fun theWholeHandshakeOfTheRealPhoneMatchesTheIndependentReferenceValueByValue() {
        val run = phone()
        val phone = run.phone
        assertEquals(QrPairingInitiator.Precheck.Ok, phone.precheck())
        assertEquals("the injected handshake id is the one in use", hsid, phone.handshakeId)

        // M1. pid, ephemeral key and nonce are the injected inputs (CONSISTENCY); the binder is the reference's.
        val m1 = phone.m1() as QrPairingMessage.Initiate
        assertArrayEquals(input("pid"), m1.pid)
        assertArrayEquals("CONSISTENCY: the injected key", data("phoneEphemeralKey"), m1.ephemeralKey)
        assertArrayEquals("CONSISTENCY: the injected nonce", input("phoneNonce"), m1.nonce)
        assertArrayEquals("binder (context + early secret + T_1 inputs)", data("binder"), m1.binder)

        // M2 then M3. Opening the reference's M3 record needs the ECDH result z, the transcript hash, the key schedule
        // and the Mac's AEAD key and IV to equal the reference's; a wrong value anywhere makes it fail.
        assertEquals(null, phone.receive(m2()))
        val show = phone.receive(m3()) as QrPairingInitiator.Step.ShowCode

        // M4. The record is sealed with the phone's AEAD key and IV over T_4, whose signature and Finished the machine
        // computed: equality with the reference's record covers T_4, the signature oracle and FIN_P.
        val m4 = show.message as QrPairingMessage.PhoneAuth
        assertArrayEquals("M4 record", data("phoneAuthRecord"), m4.record)
        assertEquals("the signature input handed to the signer is the reference's", 1, run.signInputs.size)
        assertArrayEquals("phone signature input", data("phoneSignatureInput"), run.signInputs[0])
        assertEquals("check code", expected.getInt("checkCode"), show.checkCode)
        assertEquals("the Mac's name as displayed", inputs.getString("macName"), show.macName)

        // M5 then the pin write.
        val write = phone.receive(m5()) as QrPairingInitiator.Step.Write
        assertFalse(write.confirm)
        assertEquals(inputs.getString("macDeviceId"), write.write.deviceId)
        assertEquals(Base64.getEncoder().encodeToString(input("macIdentityKey")), write.write.identityKey)
        assertEquals(inputs.getString("macName"), write.write.name)

        // M6 and the hand-over.
        val m6 = phone.m6() as QrPairingMessage.Done
        assertArrayEquals("DONE_P", data("donePhone"), m6.mac)
        val handOver = phone.handOver()
        assertEquals("session id", text("sessionId"), handOver.sessionId)
        assertArrayEquals("session key", data("sessionKey"), handOver.sessionKey)
    }

    @Test
    fun anyChangedBitOfTheMacAuthenticationRecordFailsTheHandshake() {
        val record = data("macAuthRecord")
        for (index in record.indices) {
            val changed = record.copyOf().also { it[index] = (it[index].toInt() xor 0x01).toByte() }
            val run = phone()
            run.phone.m1()
            assertEquals(null, run.phone.receive(m2()))
            val step = run.phone.receive(m3(changed))
            assertTrue("record byte $index: $step", step is QrPairingInitiator.Step.Fail)
            assertTrue("no signature was made for a record that did not open", run.signInputs.isEmpty())
        }
    }

    @Test
    fun anyChangedBitOfTheMacsDoneValueNeverWrites() {
        val mac = data("doneMac")
        for (index in mac.indices) {
            val changed = mac.copyOf().also { it[index] = (it[index].toInt() xor 0x01).toByte() }
            val run = phone()
            run.phone.m1()
            run.phone.receive(m2())
            assertTrue(run.phone.receive(m3()) is QrPairingInitiator.Step.ShowCode)
            val step = run.phone.receive(m5(changed))
            assertTrue("DONE_M byte $index: $step", step is QrPairingInitiator.Step.Fail)
        }
    }

    @Test
    fun aChangedMacEphemeralKeyOrNonceFailsBeforeAnyKeyIsTrusted() {
        // An invalid point (a coordinate byte changed), the all-zero point and a changed Mac nonce.
        val wrongPoint = data("macEphemeralKey").also { it[40] = (it[40].toInt() xor 0x01).toByte() }
        val cases = listOf(
            QrPairingMessage.Response(hsid, wrongPoint, input("macNonce")),
            QrPairingMessage.Response(hsid, ByteArray(65), input("macNonce")),
        )
        for (message in cases) {
            val run = phone()
            run.phone.m1()
            val first = run.phone.receive(message)
            val second = if (first == null) run.phone.receive(m3()) else first
            assertTrue("$message: $second", second is QrPairingInitiator.Step.Fail)
        }
        // A changed nonce changes T_2 and so every key: the reference's M3 no longer opens.
        val nonce = input("macNonce").also { it[0] = (it[0].toInt() xor 0x01).toByte() }
        val run = phone()
        run.phone.m1()
        assertEquals(null, run.phone.receive(QrPairingMessage.Response(hsid, data("macEphemeralKey"), nonce)))
        assertTrue(run.phone.receive(m3()) is QrPairingInitiator.Step.Fail)
    }

    @Test
    fun aMessageOfAnotherHandshakeIsAProtocolFailure() {
        val run = phone()
        run.phone.m1()
        val other = QrPairingMessage.Response(hsid.dropLast(1) + (if (hsid.last() == 'b') 'c' else 'b'), data("macEphemeralKey"), input("macNonce"))
        assertNotEquals(hsid, other.handshakeId)
        assertEquals(QrPairingInitiator.Failure.PROTOCOL, (run.phone.receive(other) as QrPairingInitiator.Step.Fail).reason)
    }

    @Test
    fun theProductionDefaultStillGeneratesFreshRandomValues() {
        val random = SecureRandom()
        val a = QrInitiatorValues.generate(random)
        val b = QrInitiatorValues.generate(random)
        assertTrue(QrPairingV1.isLowercaseUuid(a.handshakeId))
        assertEquals(32, a.nonce.size)
        assertNotEquals(a.handshakeId, b.handshakeId)
        assertFalse(a.nonce.contentEquals(b.nonce))
        assertFalse(a.ephemeral.private.encoded.contentEquals(b.ephemeral.private.encoded))
        // And an initiator built without the parameter uses them: two of them never send the same M1 values.
        val payload = (QrPairingV1.scan(text("uri")) as QrPairingV1.ScanResult.Code).payload
        fun m1() = QrPairingInitiator(payload, QrScanMode.New, "d", "n", input("phoneIdentityKey"), { null }, { null }).m1() as QrPairingMessage.Initiate
        val first = m1()
        val second = m1()
        assertEquals(65, first.ephemeralKey.size)
        assertFalse(first.ephemeralKey.contentEquals(second.ephemeralKey))
        assertFalse(first.nonce.contentEquals(second.nonce))
        assertNotEquals(first.handshakeId, second.handshakeId)
    }

    @Test
    fun noProductionCodeInjectsFixedHandshakeValues() {
        // A supplementary static check (a source scan run as a test): the values class is built only inside its own
        // file, and the coordinator's call of the initiator passes no `fresh`.
        val main = File(System.getProperty("bridgey.repoRoot"), "android/app/src/main/java/dev/bridgey/android")
        val users = main.walkTopDown().filter { it.extension == "kt" && it.name != "QrPairingInitiator.kt" && it.readText().contains("QrInitiatorValues") }.map { it.name }.toList()
        assertEquals("production files that use QrInitiatorValues", emptyList<String>(), users)
        val coordinator = File(main, "PairingCoordinator.kt").readText()
        val start = coordinator.indexOf("QrPairingInitiator(")
        assertTrue(start >= 0)
        var depth = 0
        var end = start
        for (i in start until coordinator.length) {
            if (coordinator[i] == '(') depth++
            if (coordinator[i] == ')') { depth--; if (depth == 0) { end = i; break } }
        }
        assertFalse("the coordinator passes no fresh values", coordinator.substring(start, end).contains("fresh"))
    }
}
