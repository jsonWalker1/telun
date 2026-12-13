package dev.bridgey.android

import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.Signature
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.util.Base64
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * TLS step 4: the phone side of pair-v1 (QrPairingInitiator's TLS path) against a Mac built only from PairTls, so every message is the
 * real protocol. Precheck, modes and the pin write are the QR v1 ones; only the messages and the pin moment differ.
 */
class PairTlsInitiatorTest {
    private fun keyPair(): KeyPair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
    private fun x963(pair: KeyPair): ByteArray {
        val w = (pair.public as ECPublicKey).w
        fun fixed(v: java.math.BigInteger) = v.toByteArray().let { if (it.size > 32) it.copyOfRange(it.size - 32, it.size) else ByteArray(32 - it.size) + it }
        return byteArrayOf(4) + fixed(w.affineX) + fixed(w.affineY)
    }
    private fun sign(pair: KeyPair, data: ByteArray): ByteArray = Signature.getInstance("SHA256withECDSA").apply { initSign(pair.private); update(data) }.sign()
    private fun sha256(d: ByteArray) = MessageDigest.getInstance("SHA-256").digest(d)

    private val macId = "ff185f1a-3937-46c7-af02-a48265daecbf"
    private val phoneId = "25b15cab-0000-4000-8000-000000000001"
    private val macKey = keyPair()
    private val phoneKey = keyPair()
    private val macLeaf = x963(keyPair())
    private val phoneLeaf = x963(keyPair())
    private val exporter = ByteArray(32) { it.toByte() }
    private val payload = QrPairingV1.Payload(ByteArray(16).also(SecureRandom()::nextBytes), ByteArray(32).also(SecureRandom()::nextBytes),
        QrPairingV1.uuidBytes(macId)!!, sha256(x963(macKey)))
    private val pins = mutableMapOf<String, QrPinned>()

    private fun initiator(mode: QrScanMode = QrScanMode.New) = QrPairingInitiator(
        payload, mode, phoneId, "Pixel 8", x963(phoneKey), { sign(phoneKey, it) },
        pinned = { id -> pins.values.firstOrNull { QrPairingInitiator.sameUuid(it.deviceId, id) } },
    )

    /** The Mac: checks the binder, signs pair.offerer over the transcript it computes itself. */
    private fun offerer(bind: PairTls.Message.Bind, signer: KeyPair = macKey, id: String = macId): Pair<PairTls.Message.Offerer, ByteArray> {
        val inputs = PairTls.Inputs(payload.secret, payload.pid, bind.nonce, exporter, id, bind.scannerId, x963(macKey), bind.scannerKey, macLeaf, phoneLeaf)
        assertArrayEquals("the binder the Mac expects", PairTls.binder(inputs), bind.binder)
        val t = PairTls.transcript(inputs, bind.binder)
        return PairTls.Message.Offerer(id, x963(macKey), "Studio Mac", sign(signer, PairTls.context(PairTls.Role.OFFERER, t))) to t
    }

    @Test fun aFullPairingShowsTheMacsCodeWritesThePinAfterAValidAcceptAndSendsDone() {
        val phone = initiator()
        assertEquals(QrPairingInitiator.Precheck.Ok, phone.precheck())
        val bind = phone.tlsBind(exporter, phoneLeaf, macLeaf)
        assertEquals(phoneId, bind.scannerId)
        val (offerer, t) = offerer(bind)
        val show = phone.receiveTls(offerer) as QrPairingInitiator.TlsStep.ShowCode
        assertFalse("a new pairing replaces nothing", show.confirmReplace)
        val kDone = PairTls.doneKey(payload.secret, exporter)
        assertEquals(PairTls.code(kDone, t).toInt(), show.checkCode)
        assertEquals("Studio Mac", show.macName)
        val scanner = show.message as PairTls.Message.Scanner
        assertTrue("the Mac can verify it", PairTls.verify(x963(phoneKey), PairTls.context(PairTls.Role.SCANNER, t), scanner.signature))
        val write = phone.receiveTls(PairTls.Message.Accept(PairTls.offererMac(kDone, t))) as QrPairingInitiator.TlsStep.Write
        assertEquals(macId, write.write.deviceId)
        assertEquals(null, write.write.expectedKey)
        assertEquals(Base64.getEncoder().encodeToString(x963(macKey)), write.write.identityKey)
        assertArrayEquals(PairTls.scannerMac(kDone, t), phone.tlsDone().mac)
    }

    @Test fun anotherMacOrAForgedSignatureIsNotTheMacYouScanned() {
        // "upper": the same UUID, not in its canonical lowercase form (PV1-5).
        for (fault in listOf("signer", "id", "upper")) {
            val phone = initiator()
            phone.precheck()
            val bind = phone.tlsBind(exporter, phoneLeaf, macLeaf)
            val (offerer, _) = when (fault) {
                "signer" -> offerer(bind, signer = keyPair())
                "id" -> offerer(bind, id = "11111111-1111-4111-8111-111111111111")
                else -> offerer(bind, id = macId.uppercase())
            }
            assertEquals(fault, QrPairingInitiator.TlsStep.Fail(QrPairingInitiator.Failure.WRONG_MAC), phone.receiveTls(offerer))
        }
    }

    @Test fun anInvalidAcceptWritesNothingAndRejectsMapToTheirReasons() {
        val phone = initiator()
        phone.precheck()
        val (offerer, _) = offerer(phone.tlsBind(exporter, phoneLeaf, macLeaf))
        phone.receiveTls(offerer)
        assertEquals(QrPairingInitiator.TlsStep.Fail(QrPairingInitiator.Failure.WRONG_MAC), phone.receiveTls(PairTls.Message.Accept(ByteArray(32))))
        val declined = initiator()
        declined.precheck()
        declined.tlsBind(exporter, phoneLeaf, macLeaf)
        assertEquals(QrPairingInitiator.TlsStep.Fail(QrPairingInitiator.Failure.DECLINED), declined.receiveTls(PairTls.Message.Reject("declined")))
        val early = initiator()
        early.precheck()
        early.tlsBind(exporter, phoneLeaf, macLeaf)
        assertEquals("accept before the offerer", QrPairingInitiator.TlsStep.Fail(QrPairingInitiator.Failure.PROTOCOL),
            early.receiveTls(PairTls.Message.Accept(ByteArray(32))))
    }

    /** PV1-2: the replacement is confirmed when pair.offerer is verified, before pair.scanner (so before the Mac's Accept and pin write). */
    @Test fun aRepairWithANewKeyAsksBeforeThePhoneSignsAndNotAfterAccept() {
        val oldKey = Base64.getEncoder().encodeToString(x963(keyPair()))
        val phone = initiator(QrScanMode.Repair(macId, "Work Mac", oldKey))
        assertEquals(QrPairingInitiator.Precheck.Ok, phone.precheck())
        val (offerer, t) = offerer(phone.tlsBind(exporter, phoneLeaf, macLeaf))
        val show = phone.receiveTls(offerer) as QrPairingInitiator.TlsStep.ShowCode
        assertTrue("asked before pair.scanner goes out", show.confirmReplace)
        assertEquals("Work Mac", show.macName)
        val write = phone.receiveTls(PairTls.Message.Accept(PairTls.offererMac(PairTls.doneKey(payload.secret, exporter), t))) as QrPairingInitiator.TlsStep.Write
        assertTrue(write.write.replaces)
        assertEquals(oldKey, write.write.expectedKey)
        assertEquals("Work Mac", write.write.name)
    }

    @Test fun aRepairWithTheSameKeyIsARefreshAndAsksNothing() {
        val sameKey = Base64.getEncoder().encodeToString(x963(macKey))
        val phone = initiator(QrScanMode.Repair(macId, "Work Mac", sameKey))
        assertEquals(QrPairingInitiator.Precheck.Ok, phone.precheck())
        val (offerer, t) = offerer(phone.tlsBind(exporter, phoneLeaf, macLeaf))
        assertFalse((phone.receiveTls(offerer) as QrPairingInitiator.TlsStep.ShowCode).confirmReplace)
        val write = phone.receiveTls(PairTls.Message.Accept(PairTls.offererMac(PairTls.doneKey(payload.secret, exporter), t))) as QrPairingInitiator.TlsStep.Write
        assertFalse(write.write.replaces)
    }
    // region PRECHECK and trust rules (QR §6.4, §6.5; moved from the QR v1 initiator tests)

    @Test fun modeNewWithTheSameKeyIsARefreshUnderTheStoredName() {
        pins[macId] = QrPinned(macId, "My Mac", Base64.getEncoder().encodeToString(x963(macKey)))
        val phone = initiator()
        assertEquals(QrPairingInitiator.Precheck.Ok, phone.precheck())
        val (offerer, t) = offerer(phone.tlsBind(exporter, phoneLeaf, macLeaf))
        val show = phone.receiveTls(offerer) as QrPairingInitiator.TlsStep.ShowCode
        assertEquals("R7: the stored name", "My Mac", show.macName)
        assertFalse(show.confirmReplace)
        val write = phone.receiveTls(PairTls.Message.Accept(PairTls.offererMac(PairTls.doneKey(payload.secret, exporter), t))) as QrPairingInitiator.TlsStep.Write
        assertEquals(Base64.getEncoder().encodeToString(x963(macKey)), write.write.expectedKey)
        assertEquals("My Mac", write.write.name)
        assertFalse(write.write.replaces)
    }

    @Test fun modeNewNeverReplacesAndFailsBeforeAnyTraffic() {
        pins[macId] = QrPinned(macId, "My Mac", Base64.getEncoder().encodeToString(x963(keyPair())))
        assertEquals(QrPairingInitiator.Precheck.AlreadyPaired("My Mac"), initiator().precheck())
        pins.clear()
        pins[macId.uppercase()] = QrPinned(macId.uppercase(), "Upper", Base64.getEncoder().encodeToString(x963(macKey)))
        assertEquals("another spelling of the same UUID", QrPairingInitiator.Precheck.AlreadyPaired("Upper"), initiator().precheck())
    }

    @Test fun repairIgnoresTheCodeOfAnotherMac() {
        val phone = initiator(QrScanMode.Repair("11111111-1111-4111-8111-111111111111", "My Mac", Base64.getEncoder().encodeToString(x963(macKey))))
        assertEquals(QrPairingInitiator.Precheck.OtherMac, phone.precheck())
    }

    @Test fun displayNamesAreSanitized() {
        assertEquals("ABCD", QrPairingNames.display("A\u0000B\u200FC\u2066D"))
        assertEquals(40, QrPairingNames.display("x".repeat(64)).length)
        assertEquals("Mac", QrPairingNames.display("\u202E"))
    }

    // endregion
}
