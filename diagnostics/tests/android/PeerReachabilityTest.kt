package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** P2: a read-only view of a peer across TCP, BLE, discovery and proven feature freshness. */
class PeerReachabilityTest {
    private val mac = "ff185f1a-0000-4000-8000-000000000001"
    private val otherMac = "fdc4c4d5-0000-4000-8000-000000000002"
    private val now = 1_000_000L

    private fun inputs(
        id: String = mac,
        tcp: PeerConnectionState = PeerConnectionState.OFFLINE,
        lastReceivedAgo: Long? = null,
        heartbeat: Boolean = true,
        link: LinkOutageTracker.PeerLink? = null,
        ble: BleStatus? = BleStatus(running = true, serving = true, links = emptyMap()),
        presence: PeerPresence? = null,
        capabilities: Boolean = false,
    ) = PeerReachabilityBuilder.Inputs(
        deviceId = id, tcpState = tcp, tcpLastReceivedMs = lastReceivedAgo?.let { now - it }, tcpHeartbeatSupported = heartbeat,
        link = link, ble = ble, presence = presence, capabilitiesReceived = capabilities, attention = false, active = false,
    )

    private fun bleWith(id: String = mac, lastReceivedAgo: Long = 2_000) =
        BleStatus(running = true, serving = true, links = mapOf(id to BleLinkStatus("a73941af", now - 60_000, now - lastReceivedAgo)))

    @Test fun tcpConnectedAndBleDisconnected() {
        val r = PeerReachabilityBuilder.build(inputs(tcp = PeerConnectionState.CONNECTED, lastReceivedAgo = 3_000, capabilities = true), now)
        assertEquals("connected", r.tcp.state)
        assertEquals(LinkLiveness.CURRENT, r.tcp.liveness)
        assertEquals(BleReachability.NoLink, r.ble)
        assertEquals(AuthenticatedPath.TCP, r.authenticatedPath)
        assertEquals("reachable", r.reachable)
        assertEquals(mapOf("features" to FeatureFreshness.VERIFIED), r.features)
    }

    @Test fun tcpDisconnectedAndBleAuthenticated() {
        val outage = LinkOutageTracker.PeerLink(
            lastDisconnect = LinkReason.HEARTBEAT to 500L,
            open = OutageSummary(500, LinkReason.HEARTBEAT, 4, LinkReason.CONNECT_TIMEOUT, null, OutageResolution.OPEN),
        )
        val r = PeerReachabilityBuilder.build(inputs(link = outage, ble = bleWith()), now)
        assertEquals(AuthenticatedPath.BLE, r.authenticatedPath)
        assertEquals(BleReachability.Authenticated("a73941af", 60_000, 2_000, LinkLiveness.CURRENT), r.ble)
        assertNull(r.tcp.liveness)
        assertEquals("heartbeat", r.tcp.lastDisconnectReason)
        assertEquals(4, r.tcp.openOutageAttempts)
        assertEquals(FeatureFreshness.UNKNOWN, r.features["features"])
    }

    @Test fun bothDisconnectedIsUnknownNotUnreachable() {
        val r = PeerReachabilityBuilder.build(inputs(), now)
        assertEquals(AuthenticatedPath.NONE, r.authenticatedPath)
        assertEquals("unknown", r.reachable)
        assertEquals(PresenceReachability.NotDiscovered, r.presence)
    }

    @Test fun unknownAndMissingDataAreNotTurnedIntoAState() {
        assertEquals(BleReachability.Disabled, PeerReachabilityBuilder.build(inputs(ble = null), now).ble)
        assertEquals(BleReachability.Disabled, PeerReachabilityBuilder.build(inputs(ble = BleStatus(false, false, emptyMap())), now).ble)
        assertEquals(BleReachability.Unavailable, PeerReachabilityBuilder.build(inputs(ble = BleStatus(true, false, emptyMap())), now).ble)
        val noTimestamp = PeerReachabilityBuilder.build(inputs(tcp = PeerConnectionState.CONNECTED), now)
        assertNull(noTimestamp.tcp.liveness)
        assertNull(noTimestamp.tcp.lastReceivedAgeMs)
        assertEquals(FeatureFreshness.NOT_RECEIVED, noTimestamp.features["features"])
        // Notifications / media are not listed on Android: no evidence exists for them.
        assertEquals(setOf("features"), noTimestamp.features.keys)
    }

    @Test fun staleLinksFollowEachTransportsOwnLimit() {
        val withHeartbeat = PeerReachabilityBuilder.build(inputs(tcp = PeerConnectionState.CONNECTED, lastReceivedAgo = 31_000, ble = bleWith(lastReceivedAgo = 16_000)), now)
        assertEquals(LinkLiveness.STALE, withHeartbeat.tcp.liveness)
        assertEquals("connected", withHeartbeat.tcp.state)
        assertEquals(LinkLiveness.STALE, (withHeartbeat.ble as BleReachability.Authenticated).liveness)
        // Without heartbeat support the session manager waits 90 s.
        val legacy = PeerReachabilityBuilder.build(inputs(tcp = PeerConnectionState.CONNECTED, lastReceivedAgo = 31_000, heartbeat = false), now)
        assertEquals(LinkLiveness.CURRENT, legacy.tcp.liveness)
    }

    @Test fun stateChangesGiveOneConsistentResultEachTime() {
        listOf(
            inputs(tcp = PeerConnectionState.CONNECTING) to AuthenticatedPath.NONE,
            inputs(tcp = PeerConnectionState.VERIFYING) to AuthenticatedPath.NONE,
            inputs(tcp = PeerConnectionState.CONNECTED, lastReceivedAgo = 1_000) to AuthenticatedPath.TCP,
            inputs(tcp = PeerConnectionState.CONNECTED, lastReceivedAgo = 1_000, ble = bleWith()) to AuthenticatedPath.BOTH,
            inputs(ble = bleWith()) to AuthenticatedPath.BLE,
            inputs() to AuthenticatedPath.NONE,
        ).forEach { (input, path) ->
            val first = PeerReachabilityBuilder.build(input, now)
            assertEquals(first, PeerReachabilityBuilder.build(input, now))
            assertEquals(path, first.authenticatedPath)
        }
    }

    @Test fun peersDoNotInfluenceEachOther() {
        val ble = bleWith(mac)
        val a = PeerReachabilityBuilder.build(inputs(mac, tcp = PeerConnectionState.CONNECTED, lastReceivedAgo = 1_000, ble = ble), now)
        val b = PeerReachabilityBuilder.build(inputs(otherMac, ble = ble), now)
        assertEquals(AuthenticatedPath.BOTH, a.authenticatedPath)
        assertEquals(AuthenticatedPath.NONE, b.authenticatedPath)
        assertEquals(BleReachability.NoLink, b.ble)
    }

    @Test fun presenceIsAHintWithKindsOnly() {
        val presence = PeerPresence(mac, "Mac", "macos", "computer", 1, listOf(PeerEndpoint("s", "MacBook-Air.local.", 42458)))
        val r = PeerReachabilityBuilder.build(inputs(presence = presence), now)
        assertEquals(PresenceReachability.Discovered(1, "hostname"), r.presence)
        assertEquals("unknown", r.reachable)
        val json = r.toJson().toString()
        assertFalse(json.contains("MacBook"))
        assertTrue(json.contains("\"reachable\":\"unknown\""))
    }
}
