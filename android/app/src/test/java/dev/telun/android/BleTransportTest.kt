package dev.telun.android

import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.security.KeyPair
import java.security.Signature
import java.util.Base64

/** BLE transport (Phase B1): handshake over production primitives, sealed link frames, stream framing. */
class BleTransportTest {
    private class Device(val id: String) {
        val pair: KeyPair = Crypto.generateKeyPair()
        val identityKey: String = Crypto.encodePublicKey(pair)
        var signs = true
        val identity = BleIdentity(id, { identityKey }, { data ->
            if (!signs) null else Base64.getEncoder().encodeToString(Signature.getInstance("SHA256withECDSA").apply {
                initSign(pair.private); update(data)
            }.sign())
        })
    }

    private val mac = Device("25b15cab-0000-4000-8000-000000000001")
    private val phone = Device("ff185f1a-0000-4000-8000-000000000002")
    private val stranger = Device("0badc0de-0000-4000-8000-000000000003")

    /** The phone trusts the Mac and the Mac trusts the phone, through their pinned identity keys. */
    private var phoneTrusts: (String) -> String? = { if (it == mac.id) mac.identityKey else null }
    private var macTrusts: (String) -> String? = { if (it == phone.id) phone.identityKey else null }

    private fun handshake(initiator: Device = mac): Triple<BleLinkCipher, BleLinkCipher, String> {
        val responder = BleResponderHandshake(phone.identity, phoneTrusts)
        val macSide = BleInitiatorHandshake(initiator.identity, macTrusts)
        val answer = responder.onOffer(macSide.offer())
        val (peer, confirm, macCipher) = macSide.onAnswer(answer)
        assertEquals(phone.id, peer)
        val (authenticated, phoneCipher) = responder.onConfirm(confirm)
        return Triple(macCipher, phoneCipher, authenticated)
    }

    private fun reason(block: () -> Unit): String = try {
        block(); fail("expected a handshake failure"); ""
    } catch (e: BleHandshakeException) {
        e.reason
    }

    private fun payload(frame: ByteArray) = frame.copyOfRange(4, frame.size)

    @Test fun trustedDevicesAuthenticateBothWaysAndExchangeSealedMessages() {
        val (macCipher, phoneCipher, peer) = handshake()
        assertEquals(mac.id, peer)
        val ping = phoneCipher.open(payload(macCipher.seal(JSONObject().put("t", "ping").put("n", 7))))
        assertEquals("ping", ping?.optString("t"))
        assertEquals(7L, ping?.optLong("n"))
        val pong = macCipher.open(payload(phoneCipher.seal(JSONObject().put("t", "pong").put("n", 7))))
        assertEquals("pong", pong?.optString("t"))
    }

    @Test fun anUntrustedDeviceIsRefusedBeforeAnyKeyWork() {
        val responder = BleResponderHandshake(phone.identity, phoneTrusts)
        val offer = BleInitiatorHandshake(stranger.identity, macTrusts).offer()
        assertEquals("not_trusted", reason { responder.onOffer(offer) })
        assertNull(responder.currentLinkId)
    }

    @Test fun aDeviceClaimingATrustedIdWithAnotherKeyIsRefused() {
        // The stranger claims the Mac's deviceId but holds its own identity key.
        val impostor = BleIdentity(mac.id, { stranger.identityKey }, stranger.identity.sign)
        val responder = BleResponderHandshake(phone.identity, phoneTrusts)
        val macSide = BleInitiatorHandshake(impostor, macTrusts)
        val (_, confirm, _) = macSide.onAnswer(responder.onOffer(macSide.offer()))
        assertEquals("identity_mismatch", reason { responder.onConfirm(confirm) })
    }

    @Test fun aPinnedKeyWithoutTheMatchingSignatureIsRefused() {
        // The pinned key is presented, but the transcript is signed by someone else.
        val forger = BleIdentity(mac.id, { mac.identityKey }, stranger.identity.sign)
        val responder = BleResponderHandshake(phone.identity, phoneTrusts)
        val macSide = BleInitiatorHandshake(forger, macTrusts)
        val (_, confirm, _) = macSide.onAnswer(responder.onOffer(macSide.offer()))
        assertEquals("bad_signature", reason { responder.onConfirm(confirm) })
    }

    @Test fun theMacRefusesAPhoneItDoesNotTrustOrThatProvesTheWrongKey() {
        macTrusts = { null }
        val responder = BleResponderHandshake(phone.identity, phoneTrusts)
        val macSide = BleInitiatorHandshake(mac.identity, macTrusts)
        assertEquals("not_trusted", reason { macSide.onAnswer(responder.onOffer(macSide.offer())) })

        macTrusts = { if (it == phone.id) stranger.identityKey else null }
        val second = BleInitiatorHandshake(mac.identity, macTrusts)
        assertEquals("identity_mismatch", reason { second.onAnswer(BleResponderHandshake(phone.identity, phoneTrusts).onOffer(second.offer())) })
    }

    @Test fun aTamperedAnswerOrConfirmIsRefused() {
        val responder = BleResponderHandshake(phone.identity, phoneTrusts)
        val macSide = BleInitiatorHandshake(mac.identity, macTrusts)
        val answer = responder.onOffer(macSide.offer())
        val swappedKey = JSONObject(answer.toString()).put("publicKey", Crypto.encodePublicKey(Crypto.generateKeyPair()))
        assertEquals("bad_proof", reason { macSide.onAnswer(swappedKey) })
        val (_, confirm, _) = macSide.onAnswer(answer)
        assertEquals("bad_proof", reason { responder.onConfirm(JSONObject(confirm.toString()).put("proof", answer.optString("proof"))) })
    }

    @Test fun trustRevokedDuringTheHandshakeIsRefused() {
        val responder = BleResponderHandshake(phone.identity) { phoneTrusts(it) }
        val macSide = BleInitiatorHandshake(mac.identity, macTrusts)
        val answer = responder.onOffer(macSide.offer())
        phoneTrusts = { null } // forgotten while the Mac computes its confirm
        val (_, confirm, _) = macSide.onAnswer(answer)
        assertEquals("not_trusted", reason { responder.onConfirm(confirm) })
    }

    @Test fun anUnavailableIdentityPresentsNothing() {
        phone.signs = false
        val responder = BleResponderHandshake(phone.identity, phoneTrusts)
        assertEquals("identity_unavailable", reason { responder.onOffer(BleInitiatorHandshake(mac.identity, macTrusts).offer()) })
    }

    @Test fun aSecondOfferOnTheSameConnectionAndAConfirmWithoutOfferAreRefused() {
        val responder = BleResponderHandshake(phone.identity, phoneTrusts)
        val macSide = BleInitiatorHandshake(mac.identity, macTrusts)
        responder.onOffer(macSide.offer())
        assertEquals("unexpected_offer", reason { responder.onOffer(macSide.offer()) })
        assertEquals("unexpected_confirm", reason { BleResponderHandshake(phone.identity, phoneTrusts).onConfirm(JSONObject()) })
    }

    @Test fun replayedReorderedTamperedAndReflectedFramesAreRejected() {
        val (macCipher, phoneCipher, _) = handshake()
        val first = payload(macCipher.seal(JSONObject().put("t", "ping").put("n", 1)))
        val second = payload(macCipher.seal(JSONObject().put("t", "ping").put("n", 2)))
        assertNull("reordered", phoneCipher.open(second))
        assertNotNull(phoneCipher.open(first))
        assertNull("replayed", phoneCipher.open(first))
        val tampered = second.copyOf().also { it[it.size - 1] = (it[it.size - 1].toInt() xor 1).toByte() }
        assertNull("tampered", phoneCipher.open(tampered))
        assertNotNull(phoneCipher.open(second))
        // A frame the phone sent cannot be fed back to the phone (per-direction keys).
        assertNull("reflected", phoneCipher.open(payload(phoneCipher.seal(JSONObject().put("t", "pong")))))
    }

    @Test fun keysAreBoundToTheLinkAndTheTranscriptCannotBeATcpSessionTranscript() {
        val (macA, _, _) = handshake()
        val (_, phoneB, _) = handshake()
        assertNull("another link's frame", phoneB.open(payload(macA.seal(JSONObject().put("t", "ping")))))
        val t = BleWire.transcript("l", "a", "b", "ea", "eb")
        assertTrue(String(t).startsWith("bridgey-ble-auth-v1\u0000"))
        assertFalse(String(t).startsWith("bridgey-auth-v1"))
    }

    /** The same values are asserted in macOS BleTransportTests (independent HKDF/AES-GCM computation). */
    @Test fun theLinkAllowlistIsTheControlPlaneOnly() {
        // Security v2 / BLE control plane: small control messages only - never KVM input, files, video,
        // pairing or notification content other than call actions.
        assertEquals(setOf(
            "media.remote.action", "notifications.action", "notifications.dismiss", "notifications.dismissMany",
            "clipboard.update", "clipboard.rich", "clipboard.ack", "clipboard.rejected",
            "battery.update", "telemetry.update", "telemetry.subscribe", "telemetry.unsubscribe",
            "find.start", "find.stop", "find.started", "find.stopped",
            "attention.report", "attention.setting",
            "phone.request", "sms.send", "calls.request", "features.link", "link.mode",
        ), BleWire.PHONE_ACCEPTED_MESSAGE_KINDS)
        assertNotNull(BleWire.parseAppMessage(JSONObject().put("t", "msg").put("kind", "media.remote.action").put("p", "{}"), BleWire.PHONE_ACCEPTED_MESSAGE_KINDS))
        for (kind in listOf("input.offer", "video.offer", "files.offer", "files.chunk", "ping.request", "notifications.sync", "calls.state", "features.update")) {
            val message = JSONObject().put("t", "msg").put("kind", kind).put("p", "{}")
            assertNull(kind, BleWire.parseAppMessage(message, BleWire.PHONE_ACCEPTED_MESSAGE_KINDS))
        }
    }

    @Test fun crossPlatformVectors() {
        val key = ByteArray(32) { (it + 1).toByte() }
        val link = "11111111-2222-4333-8444-555555555555"
        fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it) }
        assertEquals("2959558b52e31ba7f411bd1730d5fb06987c5243be0d5012a730d633b4b3565f",
            hex(ChannelSecurity.deriveChannelKey(key, link, "ble", "i2r")))
        assertEquals("af4d45f54eb93657480b660b8157b3054133f3aeb60bc66044306ead72792bf1",
            hex(ChannelSecurity.deriveChannelKey(key, link, "ble", "r2i")))
        // The phone's first sealed frame ({"t":"ready"}, sequence 0, fixed nonce) opens on the initiator side.
        val sealed = "01000102030405060708090a0bb4e272c12bb6fc82014e0b3b2e6b9c56a3489888734685ba967a9d1bfcb32a607029ea3449"
            .chunked(2).map { it.toInt(16).toByte() }.toByteArray()
        assertEquals("ready", BleLinkCipher.forInitiator(key, link).open(sealed)?.optString("t"))
        assertArrayEquals("bridgey-ble-auth-v1\u0000l\u0000a\u0000b\u0000x\u0000y".toByteArray(), BleWire.transcript("l", "a", "b", "x", "y"))
        assertEquals("8f700001-bbf7-48b7-b961-96ea99d3934c", BleWire.SERVICE_UUID.toString())
    }

    @Test fun framesAreReassembledFromArbitraryChunksAndLimitsAreEnforced() {
        val frames = listOf(BleWire.frame(ByteArray(700) { 1 }), BleWire.frame(ByteArray(3) { 2 }))
        val stream = frames.reduce(ByteArray::plus)
        val decoder = BleFrameDecoder().apply { maxFrame = BleWire.MAX_FRAME }
        val out = stream.toList().chunked(BleWire.chunkSize(517)).flatMap { decoder.push(it.toByteArray()) }
        assertEquals(2, out.size)
        assertArrayEquals(ByteArray(700) { 1 }, out[0])
        assertEquals(512, BleWire.chunkSize(517)) // never above the attribute limit (514 corrupted the stream)
        assertEquals(20, BleWire.chunkSize(23))
        // Before authentication a handshake-sized frame is the most that is accepted.
        val early = BleFrameDecoder()
        try {
            early.push(BleWire.frame(ByteArray(BleWire.MAX_HANDSHAKE_FRAME + 1)))
            fail("oversized frame accepted")
        } catch (e: BleFrameException) {
            assertEquals("bad_frame_length", e.reason)
        }
        try {
            BleFrameDecoder().push(byteArrayOf(0, 0, 0, 0))
            fail("empty frame accepted")
        } catch (e: BleFrameException) {
            assertEquals("bad_frame_length", e.reason)
        }
    }
}
