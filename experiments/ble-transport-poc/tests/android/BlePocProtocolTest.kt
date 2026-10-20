package dev.bridgey.android

import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.fail
import org.junit.Test
import java.security.KeyPair
import java.security.Signature
import java.util.Base64

/** Protocol layer of the BLE transport POC: pure JVM, no Bluetooth, no sockets. */
class BlePocProtocolTest {
    private class Identity {
        val pair: KeyPair = Crypto.generateKeyPair()
        val publicKey: String = Crypto.encodePublicKey(pair)
        fun sign(data: ByteArray): String = Base64.getEncoder().encodeToString(
            Signature.getInstance("SHA256withECDSA").apply { initSign(pair.private); update(data) }.sign(),
        )
    }

    private val mac = Identity()
    private val phone = Identity()
    private val macId = "ff185f1a-mac"
    private val phoneId = "25b15cab-phone"

    private fun handshake(
        phoneTrusts: Map<String, String> = mapOf(macId to mac.publicKey),
        macTrusts: Map<String, String> = mapOf(phoneId to phone.publicKey),
        macSigner: (ByteArray) -> String? = mac::sign,
        transport: String = "ble",
    ): Pair<PocChannel, PocChannel> {
        val initiator = PocInitiator(macId, phoneId, macSigner, macTrusts::get, transport)
        val responder = PocResponder(phoneId, phone::sign, phoneTrusts::get, transport)
        val reply = responder.onHello(JSONObject(initiator.hello().toString()))
        val (auth, macChannel) = initiator.onHello(JSONObject(reply.toString()))
        return macChannel to responder.onAuth(JSONObject(auth.toString()))
    }

    private fun payloadOf(frame: ByteArray) = frame.copyOfRange(4, frame.size)

    @Test fun trustedPeersAuthenticateAndExchangeMessagesBothWays() {
        val (macSide, phoneSide) = handshake()
        assertEquals(phoneId, macSide.peerId)
        assertEquals(macId, phoneSide.peerId)
        assertArrayEquals("ping".toByteArray(), phoneSide.open(payloadOf(macSide.seal("ping".toByteArray()))))
        assertArrayEquals("pong".toByteArray(), macSide.open(payloadOf(phoneSide.seal("pong".toByteArray()))))
    }

    @Test fun anUntrustedInitiatorIsRejectedBeforeAnythingIsSent() {
        try {
            handshake(phoneTrusts = emptyMap())
            fail()
        } catch (e: PocHandshakeException) {
            assertEquals("untrusted_peer", e.reason)
        }
    }

    @Test fun aDeviceClaimingATrustedIdWithAnotherKeyFailsTheSignatureCheck() {
        val impostor = Identity()
        try {
            handshake(macSigner = impostor::sign)
            fail()
        } catch (e: PocHandshakeException) {
            assertEquals("bad_signature", e.reason)
        }
    }

    @Test fun aResponderThatIsNotTheExpectedPeerIsRejected() {
        val initiator = PocInitiator(macId, "someone-else", mac::sign, mapOf(phoneId to phone.publicKey)::get, "ble")
        val reply = PocResponder(phoneId, phone::sign, mapOf(macId to mac.publicKey)::get, "ble").onHello(initiator.hello())
        try {
            initiator.onHello(reply)
            fail()
        } catch (e: PocHandshakeException) {
            assertEquals("unexpected_peer", e.reason)
        }
    }

    @Test fun channelsOfDifferentTransportsCannotReadEachOther() {
        val (bleMac, _) = handshake(transport = "ble")
        val (_, tcpPhone) = handshake(transport = "tcp")
        assertNull(tcpPhone.open(payloadOf(bleMac.seal("x".toByteArray()))))
    }

    @Test fun tamperedReplayedAndReorderedFramesAreRejected() {
        val (macSide, phoneSide) = handshake()
        val first = payloadOf(macSide.seal("1".toByteArray()))
        val second = payloadOf(macSide.seal("2".toByteArray()))
        val tampered = first.copyOf().also { it[it.size - 1] = (it[it.size - 1] + 1).toByte() }
        assertNull(phoneSide.open(tampered))
        assertNull("reordered", phoneSide.open(second))
        assertNotNull(phoneSide.open(first))
        assertNull("replayed", phoneSide.open(first))
        assertNotNull(phoneSide.open(second))
        assertEquals(3, phoneSide.rejected)
    }

    @Test fun framesSurviveArbitraryChunking() {
        val decoder = PocFrameDecoder()
        val stream = PocWire.frame("hello".toByteArray()) + PocWire.frame(ByteArray(0)) + PocWire.frame(ByteArray(3000) { 7 })
        val frames = stream.toList().chunked(17).flatMap { decoder.push(it.toByteArray()) }
        assertEquals(listOf(5, 0, 3000), frames.map { it.size })
    }

    @Test fun anOversizedFrameIsRefused() {
        try {
            PocFrameDecoder(maxFrame = 10).push(PocWire.frame(ByteArray(11)))
            fail()
        } catch (_: IllegalStateException) {
        }
    }

    @Test fun anOperationIsAppliedOnceWhicheverTransportDeliversItAndStateNeverGoesBack() {
        val state = PocPeerState()
        assertEquals("applied", state.apply("op-1", "notif", 1))
        assertEquals("duplicate", state.apply("op-1", "notif", 1)) // the same operation over the other transport
        assertEquals("applied", state.apply("op-3", "notif", 3))
        assertEquals("stale", state.apply("op-2", "notif", 2)) // arrived late over the slower transport
        assertEquals(3L, state.version("notif"))
        assertEquals(1, state.duplicates)
        assertEquals(1, state.stale)
    }

    /** Fixed vectors shared with BlePocProtocolTests.swift (HKDF cross-checked with Python hmac, AES-GCM with CryptoKit). */
    @Test fun keyDerivationAndSealingMatchTheMacImplementation() {
        fun hex(b: ByteArray) = b.joinToString("") { "%02x".format(it) }
        val key = PocCrypto.hkdf(ByteArray(32) { 1 }, ByteArray(32) { 2 }, "bridgey-poc-v1|ble|i2r")
        assertEquals("47902807be3d50814cfd4eec81a80416f8c304d2be69ab3d1e4d0a09b56cb635", hex(key))
        val aad = byteArrayOf(1) + ByteArray(8) { i -> if (i == 7) 5 else 0 }
        assertEquals("e42acb0744c2a952e367ca9554c59a61b6f27ad6c7", hex(PocCrypto.seal(key, 5, aad, "hello".toByteArray())))
    }
}
