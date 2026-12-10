package dev.bridgey.android

import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.Signature
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.util.Base64
import java.util.UUID
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * QR Pairing v1 phase 2: the phone initiator (§6.0, §6.4, §6.5) against a Mac built only from the phase 1
 * core, so every message is the real protocol.
 */
class QrPairingInitiatorTest {
    private val q = QrPairingV1

    private enum class RecordFault { NONE, TAMPERED, WRONG_DIRECTION }

    private fun keyPair(): KeyPair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()

    private fun x963(pair: KeyPair): ByteArray {
        val w = (pair.public as ECPublicKey).w
        fun fixed(v: java.math.BigInteger) = v.toByteArray().let { if (it.size > 32) it.copyOfRange(it.size - 32, it.size) else ByteArray(32 - it.size) + it }
        return byteArrayOf(4) + fixed(w.affineX) + fixed(w.affineY)
    }

    private fun signer(pair: KeyPair): (ByteArray) -> ByteArray? = { data ->
        Signature.getInstance("SHA256withECDSA").apply { initSign(pair.private); update(data) }.sign()
    }

    /** The Mac side of §6.3 / §4.3 from the phase 1 core only (no state machine, no checks of its own). */
    private class TestMac(
        val deviceId: String = UUID.randomUUID().toString().lowercase(),
        val name: String = "Studio Mac",
        fingerprint: ByteArray? = null,
    ) {
        private val q = QrPairingV1
        val key: KeyPair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
        val publicKey: ByteArray = run {
            val w = (key.public as ECPublicKey).w
            fun fixed(v: java.math.BigInteger) = v.toByteArray().let { if (it.size > 32) it.copyOfRange(it.size - 32, it.size) else ByteArray(32 - it.size) + it }
            byteArrayOf(4) + fixed(w.affineX) + fixed(w.affineY)
        }
        val payload = QrPairingV1.Payload(ByteArray(16).also(SecureRandom()::nextBytes), ByteArray(32).also(SecureRandom()::nextBytes),
            q.uuidBytes(deviceId)!!, fingerprint ?: MessageDigest.getInstance("SHA-256").digest(publicKey))
        private var ctx = ByteArray(0); private var t1 = ByteArray(0); private var t2 = ByteArray(0); private var t3 = ByteArray(0)
        private var th4 = ByteArray(0)
        private var hs: QrPairingV1.Handshake? = null
        var phoneAuth: QrPairingV1.Authentication? = null
        var checkCode = -1
        var signAs: KeyPair = key

        // Faults for the failing-branch tests (M2.2); all off by default, so the other tests are unchanged.
        var finishedFault = false
        var idOverride: String? = null
        var recordFault = RecordFault.NONE

        fun replies(m1: QrPairingMessage.Initiate): List<QrPairingMessage> {
            ctx = q.context(payload.pid, payload.macId, payload.macFingerprint, m1.handshakeId)
            val early = QrPairingV1.EarlySecret(payload.secret)
            check(q.macEquals(early.binder(ctx, m1.ephemeralKey, m1.nonce), m1.binder)) { "binder" }
            t1 = q.item(0x10, m1.ephemeralKey) + q.item(0x11, m1.nonce) + q.item(0x12, m1.binder)
            val eM = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
            val w = (eM.public as ECPublicKey).w
            fun fixed(v: java.math.BigInteger) = v.toByteArray().let { if (it.size > 32) it.copyOfRange(it.size - 32, it.size) else ByteArray(32 - it.size) + it }
            val eMRaw = byteArrayOf(4) + fixed(w.affineX) + fixed(w.affineY)
            val nM = ByteArray(32).also(SecureRandom()::nextBytes)
            t2 = q.item(0x20, eMRaw) + q.item(0x21, nM)
            val keys = early.handshake(q.sharedSecret(eM.private, m1.ephemeralKey)!!, q.transcriptHash(ctx, t1, t2))
            hs = keys
            val idM = q.item(0x30, (idOverride ?: deviceId).toByteArray()) + q.item(0x31, name.toByteArray()) + q.item(0x32, publicKey)
            val sig = Signature.getInstance("SHA256withECDSA").apply {
                initSign(signAs.private); update(q.signatureInput(mac = true, q.transcriptHash(ctx, t1, t2, idM)))
            }.sign()
            val sigM = q.item(0x33, sig)
            val finM = if (finishedFault) ByteArray(32) else q.mac(keys.macToPhone.finishedKey, q.transcriptHash(ctx, t1, t2, idM, sigM))
            t3 = idM + sigM + q.item(0x34, finM)
            val sealKeys = if (recordFault == RecordFault.WRONG_DIRECTION) keys.phoneToMac else keys.macToPhone
            val record = QrPairingV1.OneShotSealer(sealKeys).seal(t3, q.macAuthAad(payload.pid)).let { sealed ->
                if (recordFault == RecordFault.TAMPERED) sealed.copyOf().also { it[3] = (it[3].toInt() xor 1).toByte() } else sealed
            }
            return listOf(
                QrPairingMessage.Response(m1.handshakeId, eMRaw, nM),
                QrPairingMessage.MacAuth(m1.handshakeId, record),
            )
        }

        fun accept(m4: QrPairingMessage.PhoneAuth): QrPairingMessage.Done {
            val keys = hs!!
            val t4 = q.open(m4.record, keys.phoneToMac, q.phoneAuthAad(payload.pid))!!
            phoneAuth = q.parseAuthentication(t4, mac = false)!!
            th4 = q.transcriptHash(ctx, t1, t2, t3, t4)
            checkCode = keys.checkCode(th4)
            return QrPairingMessage.Done(m4.handshakeId, keys.doneMac(th4))
        }

        fun verifyDone(m6: QrPairingMessage.Done, m5: QrPairingMessage.Done): Boolean {
            val keys = hs!!
            return q.macEquals(keys.donePhone(th4, q.transcriptHash(ctx, t1, t2, t3, th4Parts(), q.item(0x50, m5.mac))), m6.mac)
        }

        private var t4Saved = ByteArray(0)
        private fun th4Parts() = t4Saved
        fun keepT4(m4: QrPairingMessage.PhoneAuth) { t4Saved = q.open(m4.record, hs!!.phoneToMac, q.phoneAuthAad(payload.pid))!! }
        fun sessionId() = hs!!.sessionId(th4)
        fun sessionKey() = hs!!.sessionKey(th4)
    }

    private val phoneKey = keyPair()
    private val phoneId = UUID.randomUUID().toString().lowercase()
    private var pins = mutableMapOf<String, QrPinned>()

    private fun initiator(mac: TestMac, mode: QrScanMode = QrScanMode.New, payload: QrPairingV1.Payload = mac.payload) = QrPairingInitiator(
        payload, mode, phoneId, "Pixel 8", x963(phoneKey), signer(phoneKey),
        pinned = { id -> pins.values.firstOrNull { QrPairingInitiator.sameUuid(it.deviceId, id) } },
    )

    private fun b64(d: ByteArray) = Base64.getEncoder().encodeToString(d)

    /** Runs the whole handshake; returns the phone's Write step and the M5/M6 pair. */
    private fun runToWrite(mac: TestMac, phone: QrPairingInitiator): QrPairingInitiator.Step.Write {
        assertEquals(QrPairingInitiator.Precheck.Ok, phone.precheck())
        val replies = mac.replies(phone.m1() as QrPairingMessage.Initiate)
        assertNull(phone.receive(replies[0]))
        val show = phone.receive(replies[1]) as QrPairingInitiator.Step.ShowCode
        val m4 = show.message as QrPairingMessage.PhoneAuth
        mac.keepT4(m4)
        val m5 = mac.accept(m4)
        assertEquals("both screens show the same code", mac.checkCode, show.checkCode)
        val step = phone.receive(m5) as QrPairingInitiator.Step.Write
        val m6 = phone.m6() as QrPairingMessage.Done
        assertTrue("the Mac verifies DONE_P", mac.verifyDone(m6, m5))
        val handOver = phone.handOver()
        assertEquals(mac.sessionId(), handOver.sessionId)
        assertArrayEquals(mac.sessionKey(), handOver.sessionKey)
        return step
    }

    // region New pairing, end to end

    @Test
    fun aNewMacPairsEndToEnd() {
        val mac = TestMac()
        val step = runToWrite(mac, initiator(mac))
        assertFalse("no confirmation for a new pin", step.confirm)
        assertEquals(QrPhonePinWrite(mac.deviceId, null, b64(mac.publicKey), "Studio Mac", replaces = false), step.write)
        assertEquals(phoneId, mac.phoneAuth!!.deviceId)
        assertEquals("Pixel 8", mac.phoneAuth!!.name)
    }

    @Test
    fun modeNewWithTheSameKeyIsARefreshUnderTheStoredName() {
        val mac = TestMac()
        pins[mac.deviceId] = QrPinned(mac.deviceId, "My Mac", b64(mac.publicKey))
        val step = runToWrite(mac, initiator(mac))
        assertFalse(step.confirm)
        assertEquals(b64(mac.publicKey), step.write.expectedKey)
        assertEquals("R7: the stored name", "My Mac", step.write.name)
        assertFalse(step.write.replaces)
    }

    @Test
    fun modeNewNeverReplacesAndFailsBeforeAnyTraffic() {
        val mac = TestMac()
        pins[mac.deviceId] = QrPinned(mac.deviceId, "My Mac", b64(x963(keyPair())))
        assertEquals(QrPairingInitiator.Precheck.AlreadyPaired("My Mac"), initiator(mac).precheck())
        pins.clear()
        pins[mac.deviceId.uppercase()] = QrPinned(mac.deviceId.uppercase(), "Upper", b64(mac.publicKey))
        assertEquals("another spelling of the same UUID", QrPairingInitiator.Precheck.AlreadyPaired("Upper"), initiator(mac).precheck())
    }

    // endregion

    // region Repair

    @Test
    fun repairWithAnotherKeyAsksTheUserAndReplacesExactlyTheTarget() {
        val mac = TestMac()
        val oldKey = b64(x963(keyPair()))
        pins[mac.deviceId] = QrPinned(mac.deviceId, "My Mac", oldKey)
        val step = runToWrite(mac, initiator(mac, QrScanMode.Repair(mac.deviceId, "My Mac", oldKey)))
        assertTrue("R3-3: confirmation after M5", step.confirm)
        assertEquals(QrPhonePinWrite(mac.deviceId, oldKey, b64(mac.publicKey), "My Mac", replaces = true), step.write)
    }

    @Test
    fun repairWithTheSameKeyIsARefreshWithoutConfirmation() {
        val mac = TestMac()
        val key = b64(mac.publicKey)
        pins[mac.deviceId] = QrPinned(mac.deviceId, "My Mac", key)
        val step = runToWrite(mac, initiator(mac, QrScanMode.Repair(mac.deviceId, "My Mac", key)))
        assertFalse(step.confirm)
        assertFalse(step.write.replaces)
    }

    @Test
    fun repairIgnoresTheCodeOfAnotherMac() {
        val target = TestMac()
        val other = TestMac()
        val phone = initiator(other, QrScanMode.Repair(target.deviceId, "My Mac", b64(target.publicKey)))
        assertEquals(QrPairingInitiator.Precheck.OtherMac, phone.precheck())
    }

    // endregion

    // region Wrong Mac, wrong secret, rejects, order

    @Test
    fun aMacThatCannotSignForTheScannedKeyIsRejected() {
        val mac = TestMac().apply { signAs = keyPair() }
        val phone = initiator(mac)
        phone.precheck()
        val replies = mac.replies(phone.m1() as QrPairingMessage.Initiate)
        phone.receive(replies[0])
        assertEquals(QrPairingInitiator.Step.Fail(QrPairingInitiator.Failure.WRONG_MAC), phone.receive(replies[1]))
    }

    @Test
    fun aMacWhoseKeyIsNotTheScannedFingerprintIsRejected() {
        // The QR names another key (a Mac showing a code for someone else's identity, §9.1).
        val mac = TestMac(fingerprint = ByteArray(32) { 7 })
        val phone = initiator(mac)
        phone.precheck()
        val replies = mac.replies(phone.m1() as QrPairingMessage.Initiate)
        phone.receive(replies[0])
        assertEquals(QrPairingInitiator.Step.Fail(QrPairingInitiator.Failure.WRONG_MAC), phone.receive(replies[1]))
    }

    @Test
    fun aMessageForAnotherHandshakeFails() {
        val phone = initiator(TestMac()).also { it.precheck(); it.m1() }
        assertEquals(QrPairingInitiator.Step.Fail(QrPairingInitiator.Failure.PROTOCOL),
            phone.receive(QrPairingMessage.Response(UUID.randomUUID().toString(), ByteArray(65), ByteArray(32))))
    }

    @Test
    fun aWrongDoneFromTheMacNeverWrites() {
        val mac = TestMac()
        val phone = initiator(mac)
        phone.precheck()
        val replies = mac.replies(phone.m1() as QrPairingMessage.Initiate)
        phone.receive(replies[0])
        val show = phone.receive(replies[1]) as QrPairingInitiator.Step.ShowCode
        mac.accept(show.message as QrPairingMessage.PhoneAuth)
        assertEquals(QrPairingInitiator.Step.Fail(QrPairingInitiator.Failure.WRONG_MAC),
            phone.receive(QrPairingMessage.Done(phone.handshakeId, ByteArray(32))))
    }

    @Test
    fun rejectsMapToTheirMessagesAndOutOfOrderFails() {
        val mac = TestMac()
        mapOf(
            QrPairingMessage.RejectReason.DECLINED to QrPairingInitiator.Failure.DECLINED,
            QrPairingMessage.RejectReason.BUSY to QrPairingInitiator.Failure.BUSY,
            QrPairingMessage.RejectReason.EXPIRED_OR_UNKNOWN to QrPairingInitiator.Failure.EXPIRED,
            QrPairingMessage.RejectReason.FAILED to QrPairingInitiator.Failure.REJECTED,
        ).forEach { (reason, failure) ->
            val phone = initiator(mac).also { it.precheck(); it.m1() }
            assertEquals(QrPairingInitiator.Step.Fail(failure), phone.receive(QrPairingMessage.Reject(phone.handshakeId, reason)))
        }
        val phone = initiator(mac).also { it.precheck(); it.m1() }
        assertEquals(QrPairingInitiator.Step.Fail(QrPairingInitiator.Failure.PROTOCOL),
            phone.receive(QrPairingMessage.Done(phone.handshakeId, ByteArray(32))))
    }

    @Test
    fun theM4CarriesALowercaseIdAndThePlatform() {
        val mac = TestMac()
        val phone = QrPairingInitiator(mac.payload, QrScanMode.New, phoneId.uppercase(), "x".repeat(80), x963(phoneKey), signer(phoneKey), { null })
        phone.precheck()
        val replies = mac.replies(phone.m1() as QrPairingMessage.Initiate)
        phone.receive(replies[0])
        val show = phone.receive(replies[1]) as QrPairingInitiator.Step.ShowCode
        mac.accept(show.message as QrPairingMessage.PhoneAuth)
        assertEquals(phoneId, mac.phoneAuth!!.deviceId)
        assertEquals(64, mac.phoneAuth!!.name.length)
    }

    // region M3 failing branches (M2.2, P0-2): each fault makes exactly one check fail

    /** The phone after M1 (precheck passed), with the Mac's M2 and M3. */
    private fun afterM1(mac: TestMac): Triple<QrPairingInitiator, QrPairingMessage, QrPairingMessage> {
        val phone = initiator(mac)
        assertEquals(QrPairingInitiator.Precheck.Ok, phone.precheck())
        val replies = mac.replies(phone.m1() as QrPairingMessage.Initiate)
        return Triple(phone, replies[0], replies[1])
    }

    @Test
    fun aSoundM3ShowsTheCodeAndSendsM4() {
        // Control: the harness without a fault reaches M4, so the failures below are the faults' own.
        val (phone, m2, m3) = afterM1(TestMac())
        assertNull(phone.receive(m2))
        val show = phone.receive(m3)
        assertTrue("expected ShowCode, got $show", show is QrPairingInitiator.Step.ShowCode)
        assertTrue((show as QrPairingInitiator.Step.ShowCode).message is QrPairingMessage.PhoneAuth)
    }

    @Test
    fun anM3WithAWrongFinishedIsRejectedAndNoM4IsSent() {
        val (phone, m2, m3) = afterM1(TestMac().apply { finishedFault = true })
        assertNull(phone.receive(m2))
        assertEquals(QrPairingInitiator.Step.Fail(QrPairingInitiator.Failure.WRONG_MAC), phone.receive(m3))
    }

    @Test
    fun anM3ForAnotherDeviceIdThanTheScannedMidIsRejected() {
        // The signature and Finished are valid over the other id: only the id-against-mid check can fail.
        val (phone, m2, m3) = afterM1(TestMac().apply { idOverride = UUID.randomUUID().toString().lowercase() })
        assertNull(phone.receive(m2))
        assertEquals(QrPairingInitiator.Step.Fail(QrPairingInitiator.Failure.WRONG_MAC), phone.receive(m3))
    }

    @Test
    fun aTamperedM3RecordIsRejected() {
        val (phone, m2, m3) = afterM1(TestMac().apply { recordFault = RecordFault.TAMPERED })
        assertNull(phone.receive(m2))
        assertEquals(QrPairingInitiator.Step.Fail(QrPairingInitiator.Failure.WRONG_MAC), phone.receive(m3))
    }

    @Test
    fun anM3SealedWithTheOtherDirectionKeyIsRejected() {
        val (phone, m2, m3) = afterM1(TestMac().apply { recordFault = RecordFault.WRONG_DIRECTION })
        assertNull(phone.receive(m2))
        assertEquals(QrPairingInitiator.Step.Fail(QrPairingInitiator.Failure.WRONG_MAC), phone.receive(m3))
    }

    @Test
    fun anInvalidEphemeralKeyInM2IsRejected() {
        val phone = initiator(TestMac()).also { it.precheck(); it.m1() }
        val offCurve = byteArrayOf(4) + ByteArray(64) { 0xFF.toByte() }
        assertEquals(QrPairingInitiator.Step.Fail(QrPairingInitiator.Failure.WRONG_MAC),
            phone.receive(QrPairingMessage.Response(phone.handshakeId, offCurve, ByteArray(32))))
        val phone2 = initiator(TestMac()).also { it.precheck(); it.m1() }
        assertEquals(QrPairingInitiator.Step.Fail(QrPairingInitiator.Failure.WRONG_MAC),
            phone2.receive(QrPairingMessage.Response(phone2.handshakeId, ByteArray(65), ByteArray(32))))
    }

    @Test
    fun m3BeforeM2IsAProtocolFailureAndEveryLaterMessageFailsToo() {
        val (phone, m2, m3) = afterM1(TestMac())
        assertEquals(QrPairingInitiator.Step.Fail(QrPairingInitiator.Failure.PROTOCOL), phone.receive(m3))
        // A failure is final: the (valid) messages that follow cannot revive the handshake.
        assertEquals(QrPairingInitiator.Step.Fail(QrPairingInitiator.Failure.PROTOCOL), phone.receive(m2))
        assertEquals(QrPairingInitiator.Step.Fail(QrPairingInitiator.Failure.PROTOCOL), phone.receive(m3))
    }

    @Test
    fun aDuplicateM2OrM3IsAProtocolFailure() {
        val (phoneA, m2a, _) = afterM1(TestMac())
        assertNull(phoneA.receive(m2a))
        assertEquals(QrPairingInitiator.Step.Fail(QrPairingInitiator.Failure.PROTOCOL), phoneA.receive(m2a))

        val (phoneB, m2b, m3b) = afterM1(TestMac())
        assertNull(phoneB.receive(m2b))
        assertTrue(phoneB.receive(m3b) is QrPairingInitiator.Step.ShowCode)
        assertEquals(QrPairingInitiator.Step.Fail(QrPairingInitiator.Failure.PROTOCOL), phoneB.receive(m3b))
    }

    // endregion

    @Test
    fun displayNamesAreSanitized() {
        assertEquals("ABCD", QrPairingNames.display("A\u0000B‏C⁦D"))
        assertEquals(40, QrPairingNames.display("x".repeat(64)).length)
        assertEquals("Mac", QrPairingNames.display("‮"))
    }

    // endregion
}
