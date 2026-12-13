package dev.bridgey.android

import java.io.File
import java.security.SecureRandom
import java.util.Base64
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test

/**
 * TLS step 2: the one opening step ([openFeaturePayload]) and the one sealing step ([sealFeatureMessage]) of feature messages.
 * Every handler and sender of the coordinator goes through them, and step 3 replaces them with TLS.
 */
class FeaturePayloadTest {
    private fun newKey() = ByteArray(32).also(SecureRandom()::nextBytes)
    private val key = newKey()
    private val payload = """{"version":1,"alertId":"active"}""".toByteArray()

    @Test fun aSealedMessageOpensWithTheSameKey() {
        val message = sealFeatureMessage("find.start", payload, "s1", key, messageId = "m1")
        assertEquals("find.start", message.kind)
        assertEquals("s1", message.sessionId)
        assertEquals("m1", message.messageId)
        assertArrayEquals(payload, openFeaturePayload(message, key))
    }

    @Test fun theSealedMessageCarriesTheTransferFields() {
        val message = sealFeatureMessage("files.chunk", payload, "s1", key, transferId = "t1", sequence = 7)
        assertEquals("t1", message.transferId)
        assertEquals(7L, message.sequence)
    }

    @Test fun everySealUsesAFreshNonce() {
        val a = sealFeatureMessage("ping.request", payload, "s1", key)
        val b = sealFeatureMessage("ping.request", payload, "s1", key)
        assertNotEquals(a.nonce, b.nonce)
        assertNotEquals(a.messageId, b.messageId)
    }

    @Test fun noKeyOpensNothing() {
        assertNull(openFeaturePayload(sealFeatureMessage("ping.request", payload, "s1", key), null))
    }

    @Test fun aMissingEnvelopeOpensNothing() {
        assertNull(openFeaturePayload(Message(kind = "clipboard.update", sessionId = "s1", messageId = "m1"), key))
        assertNull(openFeaturePayload(Message(kind = "clipboard.update", sessionId = "s1", messageId = "m1", nonce = "AAAAAAAAAAAAAAAA"), key))
    }

    @Test fun aTamperedCiphertextOrAnotherKeyOpensNothing() {
        val message = sealFeatureMessage("clipboard.update", payload, "s1", key)
        val bytes = Base64.getDecoder().decode(message.ciphertext).also { it[0] = (it[0].toInt() xor 1).toByte() }
        assertNull(openFeaturePayload(message.copy(ciphertext = Base64.getEncoder().encodeToString(bytes)), key))
        assertNull(openFeaturePayload(message, newKey()))
        assertNull(openFeaturePayload(message.copy(ciphertext = "not base64"), key))
    }

    // TLS step 3: on an authenticated TLS session the payload travels as is, in `payload`.

    @Test fun aPlainMessageCarriesThePayloadAndNoV1Envelope() {
        val message = plainFeatureMessage("files.chunk", payload, "tls1", messageId = "m1", transferId = "t1", sequence = 3)
        assertNull(message.nonce)
        assertNull(message.ciphertext)
        assertArrayEquals(payload, openPlainPayload(message))
        assertArrayEquals("the field survives the wire codec", payload, openPlainPayload(Message.decode(message.encode())))
    }

    @Test fun thePlainAndTheV1PathsNeverOpenEachOther() {
        assertNull(openFeaturePayload(plainFeatureMessage("clipboard.update", payload, "s1"), key))
        assertNull(openPlainPayload(sealFeatureMessage("clipboard.update", payload, "s1", key)))
        assertNull(openPlainPayload(Message(kind = "clipboard.update", sessionId = "s1", payload = "not base64!")))
    }

    @Test fun theTlsInputFeedsTheReadLoopTimesOutAndEnds() {
        val input = TlsLineInput(timeoutMillis = 50)
        input.offer("hel".toByteArray())
        input.offer("lo\n".toByteArray())
        val buffer = ByteArray(16)
        assertEquals(3, input.read(buffer, 0, 16))
        assertEquals(3, input.read(buffer, 0, 16))
        assertEquals("lo\n", String(buffer, 0, 3))
        assertThrows(java.net.SocketTimeoutException::class.java) { input.read(buffer, 0, 16) }
        input.finish()
        assertEquals(-1, input.read(buffer, 0, 16))
        assertEquals("ended for good", -1, input.read())
        input.offer("late".toByteArray())
        assertEquals("nothing after the end", -1, input.read(buffer, 0, 16))
    }

    /**
     * Source scan (the coordinator is not unit-testable): no handler or sender decrypts or encrypts on its own, and the
     * two handlers that ignore a message WITHOUT an envelope but end the session for one that does not open (clipboard,
     * features.update) keep that difference (code review of step 2).
     */
    @Test fun theCoordinatorSealsAndOpensOnlyThroughTheTwoSteps() {
        val source = File(System.getProperty("bridgey.repoRoot"), "android/app/src/main/java/dev/bridgey/android/PairingCoordinator.kt").readText()
        assertEquals("only openFeaturePayload decrypts", 1, Regex("""Crypto\.decrypt\(""").findAll(source).count())
        assertEquals("only sealFeatureMessage encrypts", 1, Regex("""Crypto\.encrypt\(""").findAll(source).count())
        val ignoreThenFail = Regex("""if \(message\.nonce == null \|\| message\.ciphertext == null\) return\n\s+val plaintext = openPayload\(current, message\) \?: return failSession""")
        assertEquals("clipboard and features.update: no envelope is ignored, a bad one ends the session", 2, ignoreThenFail.findAll(source).count())
    }
}
