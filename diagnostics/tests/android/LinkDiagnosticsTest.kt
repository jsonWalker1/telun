package dev.bridgey.android

import java.io.IOException
import java.net.ConnectException
import java.net.NoRouteToHostException
import java.net.SocketTimeoutException
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LinkDiagnosticsTest {
    private class MemoryStore(val values: MutableMap<String, String> = mutableMapOf()) : OutageStore {
        override fun all(): Map<String, String> = values.toMap()
        override fun save(deviceId: String, summary: String) { values[deviceId] = summary }
        override fun remove(deviceId: String) { values.remove(deviceId) }
    }

    private var clock = 1_000L
    private fun tracker(store: OutageStore = MemoryStore()) = LinkOutageTracker(store) { clock }
    private val mac = "ff185f1a-3937-46c7-af02-a48265daecbf"

    // Classification

    @Test fun connectFailuresAreClassifiedFromTheReportedErrno() {
        assertEquals(LinkReason.CONNECT_TIMEOUT, classifyConnectFailure(SocketTimeoutException("failed to connect after 5000ms")))
        assertEquals(LinkReason.HOST_UNREACHABLE, classifyConnectFailure(ConnectException("failed to connect: isConnected failed: EHOSTUNREACH (No route to host)")))
        assertEquals(LinkReason.HOST_UNREACHABLE, classifyConnectFailure(NoRouteToHostException("No route to host")))
        assertEquals(LinkReason.NETWORK_UNREACHABLE, classifyConnectFailure(ConnectException("connect failed: ENETUNREACH (Network is unreachable)")))
        assertEquals(LinkReason.CONNECTION_REFUSED, classifyConnectFailure(ConnectException("failed to connect: ECONNREFUSED (Connection refused)")))
        assertEquals(LinkReason.CONNECTION_REFUSED, classifyConnectFailure(ConnectException("Connection refused")))
        assertEquals(LinkReason.UNKNOWN, classifyConnectFailure(IOException("something else")))
        assertEquals(LinkReason.UNKNOWN, classifyConnectFailure(IllegalStateException()))
    }

    @Test fun readLoopEndsAreClassifiedWithoutGuessing() {
        assertEquals(LinkReason.PEER_CLOSED, classifyReadLoopEnd(null))
        assertEquals(LinkReason.PROTOCOL_ERROR, classifyReadLoopEnd(ProtocolFrameTooLargeException()))
        assertEquals(LinkReason.READ_WRITE_ERROR, classifyReadLoopEnd(java.net.SocketException("Connection reset")))
        assertEquals(LinkReason.UNKNOWN, classifyReadLoopEnd(IllegalStateException()))
    }

    // Outage lifecycle

    @Test fun aLostSessionStartsOneOutage() {
        val tracker = tracker()
        assertEquals(listOf(LinkEvent.OutageStarted(mac, LinkReason.HEARTBEAT)), tracker.disconnected(mac, LinkReason.HEARTBEAT))
        assertEquals(OutageResolution.OPEN, tracker.links()[mac]?.open?.resolution)
        // A second end during the same outage starts nothing new.
        assertTrue(tracker.disconnected(mac, LinkReason.PEER_CLOSED).isEmpty())
        assertEquals(LinkReason.HEARTBEAT, tracker.links()[mac]?.open?.reason)
    }

    @Test fun repeatedFailuresInOneOutageAreCountedButReportedSparingly() {
        val tracker = tracker()
        tracker.disconnected(mac, LinkReason.NETWORK_LOST)
        val reported = (1..20).flatMap { tracker.connectFailed(mac, LinkReason.HOST_UNREACHABLE) }
        assertEquals(listOf(1, 10, 20), reported.filterIsInstance<LinkEvent.ConnectFailed>().map { it.attempts })
        assertEquals(20, tracker.links()[mac]?.open?.attempts)
        // A different failure is reported at once.
        val changed = tracker.connectFailed(mac, LinkReason.CONNECT_TIMEOUT)
        assertEquals(listOf(LinkEvent.ConnectFailed(mac, LinkReason.CONNECT_TIMEOUT, 21)), changed)
    }

    @Test fun aFailedConnectWithoutAnOpenOutageStartsOne() {
        val events = tracker().connectFailed(mac, LinkReason.CONNECTION_REFUSED)
        assertEquals(
            listOf(LinkEvent.OutageStarted(mac, LinkReason.CONNECTION_REFUSED), LinkEvent.ConnectFailed(mac, LinkReason.CONNECTION_REFUSED, 1)),
            events,
        )
    }

    @Test fun recoveryClosesTheOutageWithItsDurationAndAttempts() {
        val store = MemoryStore()
        val tracker = tracker(store)
        tracker.disconnected(mac, LinkReason.HEARTBEAT)
        clock += 500
        tracker.connectFailed(mac, LinkReason.HOST_UNREACHABLE)
        tracker.connectFailed(mac, LinkReason.HOST_UNREACHABLE)
        clock += 4_000
        assertEquals(listOf(LinkEvent.Recovered(mac, 4_500, 2)), tracker.connected(mac))
        assertNull(tracker.links()[mac]?.open)
        val last = tracker.lastOutages().getValue(mac)
        assertEquals(OutageResolution.RECOVERED, last.resolution)
        assertEquals(4_500L, last.durationMs)
        assertEquals(OutageResolution.RECOVERED, OutageSummary.fromJson(store.values.getValue(mac))?.resolution)
        // Connecting without an outage records nothing.
        assertTrue(tracker.connected(mac).isEmpty())
    }

    @Test fun aNewOutageAfterRecoveryIsSeparate() {
        val tracker = tracker()
        tracker.disconnected(mac, LinkReason.HEARTBEAT)
        tracker.connected(mac)
        clock += 10_000
        assertEquals(listOf(LinkEvent.OutageStarted(mac, LinkReason.PEER_CLOSED)), tracker.disconnected(mac, LinkReason.PEER_CLOSED))
        assertEquals(0, tracker.links()[mac]?.open?.attempts)
        assertEquals(11_000L, tracker.links()[mac]?.open?.startedAtMs)
    }

    // Persistence across a restart

    @Test fun anOutageOpenWhenTheProcessEndedIsReportedAsAppRestarted() {
        val store = MemoryStore()
        tracker(store).apply {
            disconnected(mac, LinkReason.HEARTBEAT)
            connectFailed(mac, LinkReason.HOST_UNREACHABLE)
        }
        // Simulated restart: a new tracker over the same store.
        val restarted = tracker(store)
        val summary = restarted.lastOutages().getValue(mac)
        assertEquals(OutageResolution.APP_RESTARTED, summary.resolution)
        assertEquals(LinkReason.HEARTBEAT, summary.reason)
        assertEquals(LinkReason.HOST_UNREACHABLE, summary.lastResult)
        assertNull(summary.durationMs)
        assertNull(restarted.links()[mac])
        // The next connect is not counted as an automatic recovery of that outage.
        assertTrue(restarted.connected(mac).isEmpty())
        assertEquals(OutageResolution.APP_RESTARTED, restarted.lastOutages().getValue(mac).resolution)
    }

    @Test fun aFailureAfterARestartContinuesTheRestoredOutageInsteadOfHidingIt() {
        val store = MemoryStore()
        tracker(store).apply {
            disconnected(mac, LinkReason.HEARTBEAT)
            repeat(3) { connectFailed(mac, LinkReason.HOST_UNREACHABLE) }
        }
        clock += 60_000
        val restarted = tracker(store)
        restarted.connectFailed(mac, LinkReason.HOST_UNREACHABLE)
        val open = restarted.links().getValue(mac).open!!
        assertEquals(1_000L, open.startedAtMs)
        assertEquals(LinkReason.HEARTBEAT, open.reason)
        assertEquals(4, open.attempts)
        assertTrue(open.restartedDuringOutage)
        clock += 1_000
        restarted.connected(mac)
        val last = restarted.lastOutages().getValue(mac)
        assertEquals(OutageResolution.RECOVERED, last.resolution)
        assertTrue("the restart stays visible", last.restartedDuringOutage)
        assertTrue(last.toJson().getBoolean("restartedDuringOutage"))
    }

    @Test fun theStoredAttemptCountIsAlwaysCurrent() {
        val store = MemoryStore()
        val tracker = tracker(store)
        repeat(7) { tracker.connectFailed(mac, LinkReason.HOST_UNREACHABLE) }
        assertEquals(7, OutageSummary.fromJson(store.values.getValue(mac))?.attempts)
    }

    @Test fun forgettingADeviceRemovesItsDiagnostics() {
        val store = MemoryStore()
        val tracker = tracker(store)
        tracker.disconnected(mac, LinkReason.HEARTBEAT)
        tracker.forget(mac)
        assertTrue(tracker.links().isEmpty())
        assertTrue(tracker.lastOutages().isEmpty())
        assertTrue(store.values.isEmpty())
    }

    @Test fun jsonDecodeFailuresAreProtocolErrors() {
        assertEquals(LinkReason.PROTOCOL_ERROR, classifyReadLoopEnd(org.json.JSONException("bad")))
    }

    @Test fun aRecoveredOutageStaysRecoveredAfterARestart() {
        val store = MemoryStore()
        tracker(store).apply { disconnected(mac, LinkReason.NETWORK_LOST); connected(mac) }
        assertEquals(OutageResolution.RECOVERED, tracker(store).lastOutages().getValue(mac).resolution)
    }

    @Test fun unreadableStoredSummariesAreIgnored() {
        assertTrue(tracker(MemoryStore(mutableMapOf(mac to "not json"))).lastOutages().isEmpty())
    }

    // Export

    @Test fun exportCarriesPeerStateWithoutFullIdsOrAddresses() {
        val tracker = tracker()
        tracker.disconnected(mac, LinkReason.HEARTBEAT)
        tracker.connectFailed(mac, LinkReason.HOST_UNREACHABLE)
        val report = PeerLinkReport(mac, "offline", null, 3, tracker.links()[mac], tracker.lastOutages()[mac]).toJson()
        assertEquals("ff185f1a", report.getString("peer"))
        assertEquals("offline", report.getString("state"))
        assertEquals(3, report.getInt("reconnectAttempts"))
        assertEquals("heartbeat", report.getJSONObject("lastDisconnect").getString("reason"))
        assertEquals("host_unreachable", report.getJSONObject("lastConnect").getString("result"))
        assertEquals("open", report.getJSONObject("openOutage").getString("resolution"))
        assertFalse(report.toString().contains(mac))
        assertFalse(report.has("lastReceivedAgeMs"))
    }

    @Test fun diagnosticEventsCarryPeerDurationAndAttemptsOnlyWhenKnown() {
        val diagnostics = BridgeyDiagnostics()
        diagnostics.record(LinkEvent.Recovered(mac, 4_500, 2))
        diagnostics.record("pairing", "connected")
        val events = diagnostics.eventsJson()
        val recovered = events.getJSONObject(0)
        assertEquals("link", recovered.getString("category"))
        assertEquals("recovered", recovered.getString("event"))
        assertEquals("ff185f1a", recovered.getString("peer"))
        assertEquals(4_500L, recovered.getLong("durationMs"))
        assertEquals(2, recovered.getInt("attempts"))
        val plain: JSONObject = events.getJSONObject(1)
        assertFalse(plain.has("peer") || plain.has("durationMs") || plain.has("attempts"))
    }
}
