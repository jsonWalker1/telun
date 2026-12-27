package dev.telun.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * P4: the delivery class declares what a message needs; in P4 every message goes over the addressed
 * peer's TCP session or is not sent - never over BLE, never twice, never to another peer.
 */
class PeerDeliveryTest {
    private class FakeSession
    private val local = "00000000-0000-4000-8000-000000000000"
    private val macA = "25b15cab-0000-4000-8000-000000000001"
    private val macB = "ff185f1a-0000-4000-8000-000000000002"

    private fun manager(vararg connected: String): Pair<PeerSessionManager<FakeSession>, Map<String, FakeSession>> {
        val peers = PeerSessionManager<FakeSession>(local)
        val sessions = connected.associateWith { id ->
            FakeSession().also {
                peers.addPending(it, initiatedLocally = true, expectedDeviceId = id)
                assertEquals(PeerIdentifyResult.IDENTIFIED, peers.identify(it, id).result)
                peers.markConnected(it)
            }
        }
        return peers to sessions
    }

    private fun deliver(
        peers: PeerSessionManager<FakeSession>, to: String, deliveryClass: DeliveryClass, linkReady: Boolean,
        kind: String = "media.remote.action.ack", enabled: Set<String> = PeerDelivery.ENABLED_SESSION_INDEPENDENT_KINDS,
    ): Pair<Boolean, List<FakeSession>> {
        val used = mutableListOf<FakeSession>()
        val sent = PeerDelivery.deliver(to, kind, deliveryClass, peers, linkReady, enabled) { used += it; true }
        return sent to used
    }

    @Test fun sessionOnlyGoesOverTheAddressedPeersSessionExactlyOnce() {
        val (peers, sessions) = manager(macA)
        val (sent, used) = deliver(peers, macA, DeliveryClass.SESSION_ONLY, linkReady = false, kind = "ping.request")
        assertTrue(sent)
        assertEquals(1, used.size)
        assertSame(sessions[macA], used.single())
    }

    @Test fun sessionOnlyNeverSelectsTheSessionIndependentRoute() {
        for (connected in listOf(true, false)) for (linkReady in listOf(true, false)) for (enabled in listOf(emptySet(), setOf("media.remote.action.ack"))) {
            assertNotEquals(DeliveryRoute.SESSION_INDEPENDENT,
                PeerDelivery.route("media.remote.action.ack", DeliveryClass.SESSION_ONLY, connected, linkReady, enabled))
        }
    }

    @Test fun smallControlAloneNeverLeavesTheSession() {
        // Only the BLE tables' kinds: smallControl on any other kind still never leaves the session.
        assertEquals(PeerDelivery.BLE_KINDS_MAC_TO_PHONE + PeerDelivery.BLE_KINDS_PHONE_TO_MAC, PeerDelivery.ENABLED_SESSION_INDEPENDENT_KINDS)
        assertFalse("ping.request" in PeerDelivery.ENABLED_SESSION_INDEPENDENT_KINDS)
        val (peers, _) = manager()
        val (sent, used) = deliver(peers, macA, DeliveryClass.SMALL_CONTROL, linkReady = true, kind = "ping.request")
        assertFalse(sent)
        assertTrue(used.isEmpty())
        assertEquals(DeliveryRoute.UNAVAILABLE, PeerDelivery.route("ping.request", DeliveryClass.SMALL_CONTROL, false, true))
        assertEquals(DeliveryRoute.SESSION_INDEPENDENT,
            PeerDelivery.route("media.remote.action.ack", DeliveryClass.SMALL_CONTROL, false, true, setOf("media.remote.action.ack")))
        assertEquals(DeliveryRoute.UNAVAILABLE,
            PeerDelivery.route("media.remote.state", DeliveryClass.SMALL_CONTROL, false, true, setOf("media.remote.action.ack")))
        assertEquals(DeliveryRoute.UNAVAILABLE,
            PeerDelivery.route("media.remote.action.ack", DeliveryClass.SMALL_CONTROL, false, false, setOf("media.remote.action.ack")))
    }

    @Test fun deliveryReachesTheAddressedPeerOnly() {
        val (peers, sessions) = manager(macA, macB)
        val (sent, used) = deliver(peers, macB, DeliveryClass.SMALL_CONTROL, linkReady = false)
        assertTrue(sent)
        assertSame(sessions[macB], used.single())
    }

    @Test fun anUnavailablePreferredPeerIsNotReplacedByAnother() {
        val (peers, _) = manager(macA)
        DeliveryClass.entries.forEach {
            val (sent, used) = deliver(peers, macB, it, linkReady = true)
            assertFalse(sent)
            assertTrue("never another device instead", used.isEmpty())
        }
    }

    @Test fun mediaGoesOverTcpWhenItCanElseOverTheSameMacsLinkAndNeverBoth() {
        fun send(peers: PeerSessionManager<FakeSession>, to: String, linked: Set<String>): Triple<Boolean, Int, Int> {
            var tcp = 0; var ble = 0
            val sent = PeerDelivery.deliver(to, "media.remote.state", DeliveryClass.SMALL_CONTROL, peers, to in linked,
                viaSessionIndependent = { ble++; true }) { tcp++; true }
            return Triple(sent, tcp, ble)
        }
        assertEquals(Triple(true, 1, 0), send(manager(macA).first, macA, setOf(macA)))
        assertEquals(Triple(true, 0, 1), send(manager().first, macA, setOf(macA)))
        assertEquals(Triple(false, 0, 0), send(manager().first, macA, emptySet()))
        assertEquals("another Mac's link is never used", Triple(false, 0, 0), send(manager(macB).first, macA, setOf(macB)))
        assertEquals("BLE off: as before", Triple(false, 0, 0), send(manager().first, macA, emptySet()))
    }

    @Test fun aConnectedSessionAlwaysWinsSoThereIsNoDualSend() {
        val (peers, sessions) = manager(macA)
        val (_, used) = deliver(peers, macA, DeliveryClass.SMALL_CONTROL, linkReady = true, enabled = setOf("media.remote.action.ack"))
        assertSame(sessions[macA], used.single())
        assertEquals(DeliveryRoute.SESSION,
            PeerDelivery.route("media.remote.action.ack", DeliveryClass.SMALL_CONTROL, true, true, setOf("media.remote.action.ack")))
    }

    @Test fun bleOnOrOffDoesNotChangeMessagesOffTheBleTables() {
        listOf("notifications.sync", "calls.state", "ping.request", "files.offer").forEach { kind ->
            DeliveryClass.entries.forEach { deliveryClass ->
                listOf(true, false).forEach { connected ->
                    assertEquals("$kind $deliveryClass connected=$connected",
                        PeerDelivery.route(kind, deliveryClass, connected, false), PeerDelivery.route(kind, deliveryClass, connected, true))
                }
            }
        }
    }

    @Test fun onlyTheSymmetricControlKindsTravelBothWays() {
        // Media and notifications have one direction each; clipboard, battery, telemetry and find go both ways.
        assertEquals(
            setOf("clipboard.update", "clipboard.rich", "clipboard.ack", "clipboard.rejected", "battery.update",
                "telemetry.update", "telemetry.subscribe", "telemetry.unsubscribe", "find.start", "find.stop", "find.started", "find.stopped",
                "features.link", "link.mode"),
            PeerDelivery.BLE_KINDS_MAC_TO_PHONE intersect PeerDelivery.BLE_KINDS_PHONE_TO_MAC,
        )
    }

    @Test fun enabledKindsAreExactlyBothBleDirections() {
        assertEquals(PeerDelivery.BLE_KINDS_MAC_TO_PHONE + PeerDelivery.BLE_KINDS_PHONE_TO_MAC, PeerDelivery.ENABLED_SESSION_INDEPENDENT_KINDS)
        assertEquals(setOf(
            "media.remote.action", "notifications.action", "notifications.dismiss", "notifications.dismissMany",
            "clipboard.update", "clipboard.rich", "clipboard.ack", "clipboard.rejected",
            "battery.update", "telemetry.update", "telemetry.subscribe", "telemetry.unsubscribe",
            "find.start", "find.stop", "find.started", "find.stopped",
            "attention.report", "attention.setting",
            "phone.request", "sms.send", "calls.request", "features.link", "link.mode",
        ), PeerDelivery.BLE_KINDS_MAC_TO_PHONE)
        assertEquals(
            setOf("media.remote.state", "media.remote.action.ack", "notifications.post", "notifications.remove",
                "clipboard.update", "clipboard.rich", "clipboard.ack", "clipboard.rejected", "battery.update",
                "telemetry.update", "telemetry.subscribe", "telemetry.unsubscribe",
                "find.start", "find.stop", "find.started", "find.stopped",
                "attention.state",
                "phone.page", "phone.changed", "sms.sent",
                "calls.started", "calls.confirmation_required", "calls.rejected", "features.link", "net.hotspot", "link.mode"),
            PeerDelivery.BLE_KINDS_PHONE_TO_MAC,
        )
        // BLE CONTROL PLANE: never sync; large data never (dismissals: D3, Mac -> phone only).
        for (kind in listOf("notifications.sync", "files.offer", "files.chunk",
            "video.offer", "input.offer", "calls.action", "calls.state", "features.update", "ping.request")) {
            assertFalse(kind, kind in PeerDelivery.ENABLED_SESSION_INDEPENDENT_KINDS)
        }
    }

    @Test fun phoneAcceptsExactlyTheMacToPhoneDirection() {
        assertEquals(PeerDelivery.BLE_KINDS_MAC_TO_PHONE, BleWire.PHONE_ACCEPTED_MESSAGE_KINDS)
    }

    @Test fun theLinkReceiveGateAcceptsExactlyTheMacToPhoneTable() {
        for (kind in PeerDelivery.BLE_KINDS_MAC_TO_PHONE) {
            assertTrue("expected $kind to be accepted", PeerDelivery.acceptsOverLink(kind))
        }
        for (kind in (PeerDelivery.BLE_KINDS_PHONE_TO_MAC - PeerDelivery.BLE_KINDS_MAC_TO_PHONE).union(
            setOf("files.offer", "pairing.request", "", "MEDIA.REMOTE.ACTION", "media.remote.action ")
        )) {
            assertFalse("expected $kind to be rejected", PeerDelivery.acceptsOverLink(kind))
        }
        assertEquals(BleWire.PHONE_ACCEPTED_MESSAGE_KINDS, PeerDelivery.BLE_KINDS_MAC_TO_PHONE)
    }

    @Test fun thePhoneSendsOnlyMacBoundKindsOverBle() {
        assertEquals(PeerDelivery.BLE_KINDS_PHONE_TO_MAC, PeerDelivery.BLE_SEND_KINDS)
        for (kind in PeerDelivery.BLE_KINDS_MAC_TO_PHONE - PeerDelivery.BLE_KINDS_PHONE_TO_MAC) {
            assertEquals(kind, DeliveryRoute.UNAVAILABLE,
                PeerDelivery.route(kind, DeliveryClass.SMALL_CONTROL, false, true, PeerDelivery.BLE_SEND_KINDS))
        }
        for (kind in PeerDelivery.BLE_KINDS_PHONE_TO_MAC) {
            assertEquals(kind, DeliveryRoute.SESSION_INDEPENDENT,
                PeerDelivery.route(kind, DeliveryClass.SMALL_CONTROL, false, true, PeerDelivery.BLE_SEND_KINDS))
        }
    }

    // The transport state (PeerTransportState) is what send() routes on.

    private fun deliver(peers: PeerSessionManager<FakeSession>, to: String, kind: String, deliveryClass: DeliveryClass,
                        transport: PeerTransportState): List<String> {
        val used = mutableListOf<String>()
        PeerDelivery.deliver(to, kind, deliveryClass, peers, transport = transport,
            viaSessionIndependent = { used += "ble"; true }) { used += "tcp"; true }
        return used
    }

    @Test fun theTransportStateUsesTheLinkOnlyWithoutASessionAndOnlyForThisPhonesKinds() {
        val (none, _) = manager()
        assertEquals(listOf("ble"), deliver(none, macA, "media.remote.state", DeliveryClass.SMALL_CONTROL, PeerTransportState(linkReady = true)))
        assertEquals(emptyList<String>(), deliver(none, macA, "media.remote.state", DeliveryClass.SMALL_CONTROL, PeerTransportState()))
        // A Mac-to-phone kind is never sent from the phone over BLE, link or not.
        assertEquals(emptyList<String>(), deliver(none, macA, "media.remote.action", DeliveryClass.SMALL_CONTROL, PeerTransportState(linkReady = true)))
        val (connected, _) = manager(macA)
        assertEquals("a connected session always wins", listOf("tcp"),
            deliver(connected, macA, "media.remote.state", DeliveryClass.SMALL_CONTROL, PeerTransportState(linkReady = true)))
    }

    @Test fun theTransportStateNeverSendsSessionOnlyKindsOverTheLink() {
        val (none, _) = manager()
        assertEquals(emptyList<String>(), deliver(none, macA, "clipboard.update", DeliveryClass.SESSION_ONLY, PeerTransportState(linkReady = true)))
        assertEquals(emptyList<String>(), deliver(none, macB, "media.remote.state", DeliveryClass.SESSION_ONLY, PeerTransportState(linkReady = true)))
    }

    // BLE CONTROL PLANE: a suspect session (the Mac already talks over its link) is skipped only by link kinds.
    @Test fun aSuspectSessionIsSkippedOnlyByKindsThatHaveTheLink() {
        val ble = PeerDelivery.BLE_SEND_KINDS
        assertTrue(PeerDelivery.sessionUsable("clipboard.ack", DeliveryClass.SMALL_CONTROL, ble, sessionSuspect = false))
        assertFalse(PeerDelivery.sessionUsable("clipboard.ack", DeliveryClass.SMALL_CONTROL, ble, sessionSuspect = true))
        assertTrue("no other route", PeerDelivery.sessionUsable("ping.request", DeliveryClass.SMALL_CONTROL, ble, sessionSuspect = true))
        assertTrue("session only", PeerDelivery.sessionUsable("clipboard.ack", DeliveryClass.SESSION_ONLY, ble, sessionSuspect = true))
        val (peers, _) = manager(macA)
        val used = mutableListOf<String>()
        PeerDelivery.deliver(macA, "clipboard.ack", DeliveryClass.SMALL_CONTROL, peers,
            PeerTransportState(linkReady = true, sessionSuspect = true),
            viaSessionIndependent = { used += "ble"; true }) { used += "tcp"; true }
        assertEquals(listOf("ble"), used)
        used.clear()
        PeerDelivery.deliver(macA, "clipboard.ack", DeliveryClass.SMALL_CONTROL, peers,
            PeerTransportState(linkReady = true, sessionSuspect = false),
            viaSessionIndependent = { used += "ble"; true }) { used += "tcp"; true }
        assertEquals(listOf("tcp"), used)
    }
}
