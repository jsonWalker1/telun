package dev.bridgey.android

import java.io.File
import java.security.SecureRandom
import java.util.Base64
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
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
