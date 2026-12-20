package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** UP-3 POC: the router's checks, without a network, keys or a coordinator. The payload arrives as is (TLS step 5). */
class FeatureRouterTest {
    private class FakeSession(
        override val id: String = "s1",
        override val connected: Boolean = true,
        override val peerConnected: Boolean = connected,
        override val routed: Boolean = true,
        override val senderDeviceId: String? = "mac-1",
    ) : FeatureRouter.SessionView {
        val seen = mutableSetOf<String>()
        override fun acceptMessageId(id: String) = seen.add(id)
    }

    private val router = FeatureRouter()
    private val received = mutableListOf<FeatureRouter.Inbound>()

    private fun b64(body: String) = java.util.Base64.getEncoder().encodeToString(body.toByteArray())

    /** [broken]: a payload that is not base64 (what a damaged or foreign message carries). */
    private fun send(session: FakeSession, kind: String, body: String, id: String = "m${received.size}-${body.hashCode()}", broken: Boolean = false) =
        router.dispatch(session, kind, session.id, id, if (broken) "not base64!" else b64(body))

    @Test
    fun onlyAPlainPayloadIsRead() {
        router.register("webcam.request") { received += it }
        assertEquals(FeatureRouter.Outcome.Handled, router.dispatch(FakeSession(), "webcam.request", "s1", "t1", b64("""{"version":1,"lens":"1×"}""")))
        assertTrue("no payload", router.dispatch(FakeSession(), "webcam.request", "s1", "t2", null) is FeatureRouter.Outcome.Invalid)
        assertTrue(router.dispatch(FakeSession(), "webcam.request", "s1", "t3", "not base64!") is FeatureRouter.Outcome.Invalid)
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
        assertTrue(send(session, "webcam.request", """{"version":1}""", broken = true) is FeatureRouter.Outcome.Invalid)
        assertTrue(send(session, "webcam.request", """not json""", id = "a") is FeatureRouter.Outcome.Invalid)
        assertTrue(send(session, "webcam.request", """{"version":2}""", id = "b") is FeatureRouter.Outcome.Invalid)
        assertTrue(received.isEmpty())
    }

    @Test
    fun aKindCanKeepTheUpstreamEndTheSessionRule() {
        router.register("screenshare.remoteStart", invalid = FeatureRouter.Invalid.END_SESSION) { received += it }
        assertTrue(send(FakeSession(), "screenshare.remoteStart", """{"version":1}""", broken = true) is FeatureRouter.Outcome.EndSession)
    }

    @Test
    fun replaysOtherSessionsAndUnroutedPeersAreIgnored() {
        router.register("webcam.control") { received += it }
        val session = FakeSession()
        assertEquals(FeatureRouter.Outcome.Handled, send(session, "webcam.control", """{"version":1}""", id = "x"))
        assertTrue(send(session, "webcam.control", """{"version":1}""", id = "x") is FeatureRouter.Outcome.Dropped)
        assertTrue(router.dispatch(session, "webcam.control", "other", "y", b64("""{"version":1}""")) is FeatureRouter.Outcome.Dropped)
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
        val outcome = router.dispatch(FakeSession(), "screenshare.remoteStop", "s1", null, b64("""{"version":1}"""))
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

    @Test
    fun aSignalNeedsNeitherAPayloadNorAMessageId() {
        router.register("telemetry.subscribe", anyPeer = true, delivery = FeatureRouter.Delivery.SIGNAL) { received += it }
        val session = FakeSession()
        assertEquals(FeatureRouter.Outcome.Handled, router.dispatch(session, "telemetry.subscribe", "s1", null, null))
        assertEquals("mac-1", received.single().sender)
        assertEquals("", received.single().messageId)
        assertTrue("another session", router.dispatch(session, "telemetry.subscribe", "old", null, null) is FeatureRouter.Outcome.Dropped)
        assertTrue("not connected", router.dispatch(FakeSession(senderDeviceId = null), "telemetry.subscribe", "s1", null, null) is FeatureRouter.Outcome.Dropped)
    }

    @Test
    fun aBodyWithoutAVersionIsAcceptedWhenTheKindDoesNotCarryOne() {
        router.register("battery.update", requireVersion = false) { received += it }
        assertEquals(FeatureRouter.Outcome.Handled, send(FakeSession(), "battery.update", """{"level":80,"isCharging":true}"""))
        assertEquals("""{"level":80,"isCharging":true}""", String(received.single().raw))
    }

    @Test
    fun aGateRunsFirstAndAGatedOffMessageLeavesItsIdUnused() {
        var open = false
        router.register("ping.request", gate = { open }) { received += it }
        val session = FakeSession()
        assertTrue(send(session, "ping.request", """{"version":1}""", id = "p1") is FeatureRouter.Outcome.Dropped)
        assertTrue("the id was not consumed", session.seen.isEmpty())
        open = true
        assertEquals(FeatureRouter.Outcome.Handled, send(session, "ping.request", """{"version":1}""", id = "p1"))
    }

    @Test
    fun aHandlerThatRejectsItsPayloadIsInvalidNotFatal() {
        router.register("find.start") { throw FeatureRouter.Rejected("alertId") }
        assertEquals(FeatureRouter.Outcome.Invalid("alertId"), send(FakeSession(), "find.start", """{"version":1}"""))
    }

    @Test
    fun anAnyPeerKindNeedsOnlyItsOwnSessionConnectedNotTheRoutedMac() {
        // A second Mac's ping or telemetry must work while the routed Mac is down (the old handlers checked the sender only).
        router.register("ping.request", anyPeer = true) { received += it }
        router.register("calls.action") { received += it }
        val secondMac = FakeSession(connected = false, peerConnected = true, routed = false, senderDeviceId = "mac-2")
        assertEquals(FeatureRouter.Outcome.Handled, send(secondMac, "ping.request", """{"version":1}"""))
        assertTrue("a routed-only kind still needs the routed Mac", send(secondMac, "calls.action", """{"version":1}""", id = "c") is FeatureRouter.Outcome.Dropped)
        val offline = FakeSession(connected = false, peerConnected = false)
        assertTrue(send(offline, "ping.request", """{"version":1}""", id = "d") is FeatureRouter.Outcome.Dropped)
    }
}
