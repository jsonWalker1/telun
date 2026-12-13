package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** UP-3 POC: the router's checks, without a network, keys or a coordinator. */
class FeatureRouterTest {
    private class FakeSession(
        override val id: String = "s1",
        override val pairingKey: ByteArray? = byteArrayOf(1),
        override val connected: Boolean = true,
        override val routed: Boolean = true,
        override val senderDeviceId: String? = "mac-1",
        override val isTls: Boolean = false,
    ) : FeatureRouter.SessionView {
        val seen = mutableSetOf<String>()
        override fun acceptMessageId(id: String) = seen.add(id)
    }

    // "Decrypts" when the nonce is "ok": the ciphertext is the plaintext.
    private val router = FeatureRouter { _, nonce, ciphertext -> if (nonce == "ok") ciphertext.toByteArray() else null }
    private val received = mutableListOf<FeatureRouter.Inbound>()

    private fun send(session: FakeSession, kind: String, body: String, id: String = "m${received.size}-${body.hashCode()}", nonce: String = "ok") =
        router.dispatch(session, kind, session.id, id, nonce, body)

    // TLS step 3: a TLS session carries the payload as is and never a V1 envelope; a V1 session never reads a payload in clear.
    @Test
    fun aTlsSessionTakesThePlainPayloadAndNothingElse() {
        router.register("webcam.request") { received += it }
        val tls = FakeSession(pairingKey = null, isTls = true)
        val plain = java.util.Base64.getEncoder().encodeToString("""{"version":1,"lens":"1×"}""".toByteArray())
        assertEquals(FeatureRouter.Outcome.Handled, router.dispatch(tls, "webcam.request", "s1", "t1", null, null, plain))
        assertTrue(router.dispatch(tls, "webcam.request", "s1", "t2", "ok", """{"version":1}""") is FeatureRouter.Outcome.Dropped)
        assertTrue(router.dispatch(tls, "webcam.request", "s1", "t3", null, null, "not base64!") is FeatureRouter.Outcome.Dropped)
        assertTrue(router.dispatch(FakeSession(), "webcam.request", "s1", "v1", null, null, plain) is FeatureRouter.Outcome.Dropped)
        assertEquals(1, received.size)
    }

    @Test
    fun aCheckedMessageReachesItsHandlerWithTheSender() {
        router.register("webcam.request") { received += it }
        val outcome = send(FakeSession(), "webcam.request", """{"version":1,"lens":"1×"}""")
        assertEquals(FeatureRouter.Outcome.Handled, outcome)
        assertEquals("mac-1", received.single().sender)
        assertEquals("1×", received.single().payload.getString("lens"))
    }

    @Test
    fun brokenMessagesAreDroppedNotTheSession() {
        router.register("webcam.request") { received += it }
        val session = FakeSession()
        assertTrue(send(session, "webcam.request", """{"version":1}""", nonce = "tampered") is FeatureRouter.Outcome.Dropped)
        assertTrue(send(session, "webcam.request", """not json""", id = "a") is FeatureRouter.Outcome.Dropped)
        assertTrue(send(session, "webcam.request", """{"version":2}""", id = "b") is FeatureRouter.Outcome.Dropped)
        assertTrue(received.isEmpty())
    }

    @Test
    fun aKindCanKeepTheUpstreamEndTheSessionRule() {
        router.register("screenshare.remoteStart", invalid = FeatureRouter.Invalid.END_SESSION) { received += it }
        assertTrue(send(FakeSession(), "screenshare.remoteStart", """{"version":1}""", nonce = "tampered") is FeatureRouter.Outcome.EndSession)
    }

    @Test
    fun replaysOtherSessionsAndUnroutedPeersAreIgnored() {
        router.register("webcam.control") { received += it }
        val session = FakeSession()
        assertEquals(FeatureRouter.Outcome.Handled, send(session, "webcam.control", """{"version":1}""", id = "x"))
        assertTrue(send(session, "webcam.control", """{"version":1}""", id = "x") is FeatureRouter.Outcome.Dropped)
        assertTrue(router.dispatch(session, "webcam.control", "other", "y", "ok", """{"version":1}""") is FeatureRouter.Outcome.Dropped)
        assertTrue(send(FakeSession(routed = false), "webcam.control", """{"version":1}""", id = "z") is FeatureRouter.Outcome.Dropped)
        assertEquals(1, received.size)
    }

    @Test
    fun anAnyPeerKindReachesItsHandlerFromAnUnroutedMacWithItsSession() {
        // Phone & Messages (review 2026-11-24, P1/F4): the handler decides by the Mac's grant, not the route.
        router.register("phone.request", anyPeer = true) { received += it }
        val unrouted = FakeSession(routed = false, senderDeviceId = "mac-2")
        assertEquals(FeatureRouter.Outcome.Handled, send(unrouted, "phone.request", """{"version":1}"""))
        assertEquals("mac-2", received.single().sender)
        assertTrue(received.single().session === unrouted)
        assertTrue(send(FakeSession(routed = false, senderDeviceId = null), "phone.request", """{"version":1}""", id = "q") is FeatureRouter.Outcome.Dropped)
    }

    @Test
    fun aMissingMessageIdIsIgnoredEvenWhereBrokenMessagesEndTheSession() {
        router.register("screenshare.remoteStop", invalid = FeatureRouter.Invalid.END_SESSION) { received += it }
        val outcome = router.dispatch(FakeSession(), "screenshare.remoteStop", "s1", null, "ok", """{"version":1}""")
        assertTrue(outcome is FeatureRouter.Outcome.Dropped)
    }

    @Test
    fun aFailingHandlerDoesNotEscapeAndUnknownKindsFallThrough() {
        router.register("webcam.state") { error("feature bug") }
        assertTrue(send(FakeSession(), "webcam.state", """{"version":1}""") is FeatureRouter.Outcome.Dropped)
        assertEquals(FeatureRouter.Outcome.NotMine, send(FakeSession(), "files.offer", """{"version":1}"""))
    }

    @Test(expected = IllegalArgumentException::class)
    fun handshakeKindsCannotBeRouted() {
        router.register("pairing.confirm") { }
    }
}
