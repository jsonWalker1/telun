package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ReconnectDiagnosticsTest {
    private val low = "25b15cab-0000-4000-8000-000000000000"
    private val high = "ff185f1a-0000-4000-8000-000000000000"

    private fun presence(id: String, vararg hosts: String) =
        PeerPresence(id, "Peer", "macos", null, 1, hosts.map { PeerEndpoint("svc", it, 42458) })

    /** A null reason exactly when ReconnectPlanner dials the peer - over every combination of inputs. */
    @Test fun skipReasonMirrorsThePlannerForEveryCombination() {
        val states = PeerConnectionState.entries
        for (local in listOf(low, high)) for (trusted in listOf(true, false)) for (state in states)
            for (sessionBusy in listOf(true, false)) for (dialing in listOf(true, false)) for (backoff in listOf(true, false))
                for (p in listOf(null, presence(if (local == low) high else low), presence(if (local == low) high else low, "192.168.0.39"))) {
                    val peer = if (local == low) high else low
                    // A connected or handshaking peer always has a session (PeerSessionManager.isBusy).
                    if (state != PeerConnectionState.OFFLINE && !sessionBusy) continue
                    val planned = ReconnectPlanner.discoveryDialTargets(
                        local, if (trusted) setOf(peer) else emptySet(), p?.let { mapOf(peer to it) } ?: emptyMap(),
                    ) { sessionBusy || dialing || backoff }.isNotEmpty()
                    val reason = reconnectSkipReason(local, peer, trusted, state, sessionBusy, dialing, backoff, p)
                    assertEquals("local=$local trusted=$trusted state=$state busy=$sessionBusy dialing=$dialing backoff=$backoff p=$p reason=$reason",
                        planned, reason == null)
                }
    }

    @Test fun reasonsAreSpecific() {
        val p = presence(high, "192.168.0.221")
        assertEquals("not_discovered", reconnectSkipReason(low, high, true, PeerConnectionState.OFFLINE, false, false, false, null))
        assertEquals("no_endpoints", reconnectSkipReason(low, high, true, PeerConnectionState.OFFLINE, false, false, false, presence(high)))
        assertEquals("peer_dials", reconnectSkipReason(high, low, true, PeerConnectionState.OFFLINE, false, false, false, presence(low, "192.168.0.39")))
        assertEquals("backoff_pending", reconnectSkipReason(low, high, true, PeerConnectionState.OFFLINE, false, false, true, p))
        assertEquals("dial_in_flight", reconnectSkipReason(low, high, true, PeerConnectionState.OFFLINE, false, true, false, p))
        assertEquals("handshake_in_progress", reconnectSkipReason(low, high, true, PeerConnectionState.VERIFYING, true, false, false, p))
        assertEquals("connected", reconnectSkipReason(low, high, true, PeerConnectionState.CONNECTED, true, false, false, p))
    }

    @Test fun aReasonIsRecordedOnceWhenItStartsAndAgainAfterADial() {
        val log = ReconnectDecisionLog()
        assertEquals(listOf(high to "not_discovered"), log.changes(mapOf(high to "not_discovered")))
        assertEquals(emptyList<Pair<String, String>>(), log.changes(mapOf(high to "not_discovered")))
        assertEquals(listOf(high to "backoff_pending"), log.changes(mapOf(high to "backoff_pending")))
        assertEquals(emptyList<Pair<String, String>>(), log.changes(mapOf(high to null))) // dialled
        assertEquals(listOf(high to "backoff_pending"), log.changes(mapOf(high to "backoff_pending")))
        assertEquals(emptyList<Pair<String, String>>(), log.changes(mapOf(high to "connected")))
        assertEquals(listOf(high to "not_discovered"), log.changes(mapOf(high to "not_discovered")))
    }

    @Test fun presenceIsTrackedForTrustedPeersOnlyAndWithoutAddresses() {
        val tracker = PresenceTracker()
        val stranger = "33333333-0000-4000-8000-000000000000"
        val first = tracker.update(setOf(high), mapOf(high to presence(high, "192.168.0.221", "fe80::1"), stranger to presence(stranger, "192.168.0.50")))
        assertEquals(listOf(PresenceChange(high, "peer_found", "ipv4_private+ipv6_link_local", 2)), first)
        assertTrue(tracker.update(setOf(high), mapOf(high to presence(high, "192.168.0.221", "fe80::1"))).isEmpty())
        assertEquals(listOf(PresenceChange(high, "peer_endpoints_changed", "ipv4_private", 1)), tracker.update(setOf(high), mapOf(high to presence(high, "192.168.0.221"))))
        assertEquals(listOf(PresenceChange(high, "peer_lost", "none", 0)), tracker.update(setOf(high), emptyMap()))
        val all = (first + tracker.update(setOf(high), mapOf(high to presence(high, "Android_AYYHWO9Q.local.")))).toString()
        assertFalse(all.contains("192.168") || all.contains("fe80") || all.contains("AYYHWO9Q") || all.contains(stranger))
    }

    @Test fun reconnectDecisionsAndDiscoveryGoToTheIncidentChannel() {
        assertTrue(BridgeyDiagnostics.isIncident("reconnect", "skipped"))
        assertTrue(BridgeyDiagnostics.isIncident("reconnect", "stopped"))
        assertTrue(BridgeyDiagnostics.isIncident("discovery", "peer_lost"))
        assertFalse(BridgeyDiagnostics.isIncident("reconnect", "scheduled"))
    }
}
