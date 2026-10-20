package dev.bridgey.android

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AttemptJournalTest {
    private val mac = "ff185f1a-3937-46c7-af02-a48265daecbf"
    private val work = "fdc4c4d5-5ad4-4695-be87-fbc6a0c633e4"

    private class MemoryShadowStore : ShadowStore {
        val values = mutableMapOf<String, String>()
        override fun all(): Map<String, String> = values.toMap()
        override fun save(key: String, value: String) { values[key] = value }
        override fun remove(key: String) { values.remove(key) }
    }

    private var wall = 1_700_000_000_000L
    private var mono = 10_000L
    private fun shadow(limit: Int = ATTEMPT_JOURNAL_LIMIT) = RetryShadow(
        store = MemoryShadowStore(),
        writes = DiagnosticWriteCounter(),
        diagnosticsTotal = { 0L },
        record = { _, _, _, _ -> },
        now = { wall },
        jitter = { 0.0 },
        mono = { mono },
        journalLimit = limit,
    )

    private fun attempts(s: RetryShadow, peer: String = mac) =
        (0 until s.report().getJSONArray("peers").length()).map { s.report().getJSONArray("peers").getJSONObject(it) }
            .first { it.getString("peer") == peer.take(8) }.getJSONArray("recentAttempts")

    private fun last(s: RetryShadow, peer: String = mac): JSONObject = attempts(s, peer).let { it.getJSONObject(it.length() - 1) }

    // Journal

    @Test fun successfulAttemptRecordsEveryObservedStageInOrder() {
        val s = shadow()
        val n = s.attemptStarted(mac, RetryTrigger.PRESENCE, "ipv4_private", 0, 1)
        s.attemptNetwork(mac, n, AttemptNetwork("wifi", "yes", "yes"))
        mono += 40; s.attemptTransport(mac, n)
        s.attemptRoute(mac, n, AttemptRoute("wifi", "socket_local_address"))
        mono += 60; s.attemptAuthenticated(mac, n, sessionPseudonym("session-1"))
        mono += 30; s.active(mac, n)
        val r = last(s)
        assertEquals("actual", r.getString("kind"))
        assertEquals("presence", r.getString("trigger"))
        assertEquals("active", r.getString("result"))
        assertEquals(40, r.getJSONObject("stages").getLong("transportMs"))
        assertEquals(100, r.getJSONObject("stages").getLong("authenticatedMs"))
        assertEquals(130, r.getJSONObject("stages").getLong("activeMs"))
        assertEquals(130, r.getLong("durationMs"))
        assertEquals("wifi", r.getJSONObject("route").getString("type"))
        assertEquals("yes", r.getJSONObject("network").getString("endpointOnWifiSubnet"))
        assertEquals(sessionPseudonym("session-1"), r.getString("session"))
        assertEquals(8, r.getString("session").length)
    }

    @Test fun failedAttemptKeepsTheClassReasonAndDuration() {
        val s = shadow()
        val n = s.attemptStarted(mac, RetryTrigger.BACKOFF, "ipv4_private", 0, 1)
        mono += 5_000
        s.attemptFailed(mac, LinkReason.CONNECT_TIMEOUT, identityMismatch = false, attempt = n)
        s.attemptRoute(mac, n, AttemptRoute("cellular", "connect_error_local_address"))
        val r = last(s)
        assertEquals("failed", r.getString("result"))
        assertEquals("unreachable", r.getString("failure"))
        assertEquals("connect_timeout", r.getString("reason"))
        assertEquals(5_000, r.getLong("durationMs"))
        assertEquals("cellular", r.getJSONObject("route").getString("type"))
        assertFalse(r.getJSONObject("stages").has("transportMs"))
    }

    @Test fun resultsAreCorrelatedToTheirOwnAttemptAndTheFirstFinalResultWins() {
        val s = shadow()
        val first = s.attemptStarted(mac, RetryTrigger.BACKOFF)
        val second = s.attemptStarted(mac, RetryTrigger.PRESENCE)
        s.active(mac, second)
        s.attemptFailed(mac, LinkReason.PEER_CLOSED, false, first)
        s.attemptFailed(mac, LinkReason.CONNECT_TIMEOUT, false, second) // late event must not overwrite "active"
        val list = attempts(s)
        assertEquals("failed", list.getJSONObject(0).getString("result"))
        assertEquals("active", list.getJSONObject(1).getString("result"))
        assertFalse(list.getJSONObject(1).has("failure"))
    }

    @Test fun anAttemptWithoutAnObservedOutcomeStaysPendingNeverSuccessful() {
        val s = shadow()
        s.attemptStarted(mac, RetryTrigger.BACKOFF)
        mono += 2_000
        val r = last(s)
        assertEquals("pending", r.getString("result"))
        assertTrue(r.getBoolean("durationOpen"))
        assertEquals(2_000, r.getLong("durationMs"))
    }

    @Test fun transportAloneOrAuthenticationAloneIsNotActive() {
        val s = shadow()
        val n = s.attemptStarted(mac, RetryTrigger.BACKOFF)
        s.attemptTransport(mac, n)
        s.attemptAuthenticated(mac, n, null)
        assertEquals("pending", last(s).getString("result"))
        s.attemptEnded(mac, n)
        assertEquals("ended_without_traffic", last(s).getString("result"))
    }

    @Test fun supersededAttemptsAreMarkedAsSuch() {
        val s = shadow()
        val n = s.attemptStarted(mac, RetryTrigger.PRESENCE)
        s.attemptSuperseded(mac, n)
        assertEquals("superseded", last(s).getString("result"))
    }

    @Test fun theJournalKeepsTheLastFiftyPerPeer() {
        val s = shadow()
        repeat(60) { s.attemptStarted(mac, RetryTrigger.BACKOFF) }
        val list = attempts(s)
        assertEquals(50, list.length())
        assertEquals(11, list.getJSONObject(0).getInt("n"))
        assertEquals(60, list.getJSONObject(49).getInt("n"))
    }

    @Test fun peersHaveSeparateJournals() {
        val s = shadow()
        val a = s.attemptStarted(mac, RetryTrigger.BACKOFF)
        val b = s.attemptStarted(work, RetryTrigger.PRESENCE)
        s.attemptFailed(work, LinkReason.HOST_UNREACHABLE, false, b)
        s.attemptFailed(mac, LinkReason.HOST_UNREACHABLE, false, b) // wrong peer for b: no effect on mac's journal entry
        assertEquals(1, attempts(s, mac).length())
        assertEquals(1, attempts(s, work).length())
        assertEquals("failed", last(s, work).getString("result"))
        assertEquals(a, last(s, mac).getInt("n"))
        assertEquals("pending", last(s, mac).getString("result"))
    }

    @Test fun missingNetworkAndRouteFactsAreExportedAsUnknown() {
        val s = shadow()
        s.attemptStarted(mac, RetryTrigger.USER)
        val r = last(s)
        assertEquals("unknown", r.getJSONObject("network").getString("default"))
        assertEquals("unknown", r.getJSONObject("route").getString("type"))
        assertEquals("none", r.getJSONObject("route").getString("evidence"))
        assertEquals("unknown", r.getJSONObject("endpoint").getString("kind"))
        assertFalse(r.getJSONObject("endpoint").has("index"))
    }

    @Test fun predictionsAreSeparateFromTheActualAttempt() {
        val s = shadow()
        repeat(6) {
            val n = s.attemptStarted(mac, RetryTrigger.BACKOFF)
            s.attemptFailed(mac, LinkReason.CONNECT_TIMEOUT, false, n)
        }
        val r = last(s)
        assertEquals("actual", r.getString("kind"))
        assertEquals("failed", r.getString("result"))
        val predicted = r.getJSONObject("predicted")
        assertTrue(predicted.getString("note").contains("not executed"))
        assertEquals("defer", predicted.getString("l5"))
        assertEquals("allow", predicted.getString("l10"))
    }

    @Test fun exportContainsNoAddresses() {
        val s = shadow()
        val n = s.attemptStarted(mac, RetryTrigger.BACKOFF, classifyEndpoint("192.168.0.221"), 0, 1)
        s.attemptNetwork(mac, n, AttemptNetwork("cellular", "yes", endpointOnSubnet("192.168.0.221", NetworkFacts("wifi", listOf("192.168.0.39" to 24)))))
        s.attemptRoute(mac, n, AttemptRoute(routeForLocalAddress("10.18.252.192", listOf(NetworkFacts("cellular", listOf("10.18.252.192" to 25)))), "connect_error_local_address"))
        s.attemptFailed(mac, LinkReason.CONNECT_TIMEOUT, false, n)
        val json = s.report().toString()
        listOf("192.168.0.221", "192.168.0.39", "10.18.252.192", mac).forEach { assertFalse(it, json.contains(it)) }
        assertEquals("cellular", last(s).getJSONObject("route").getString("type"))
        assertEquals("yes", last(s).getJSONObject("network").getString("endpointOnWifiSubnet"))
    }

    // Network facts (pure)

    @Test fun endpointsAreClassifiedFromTheirLiteralOnly() {
        assertEquals("ipv4_private", classifyEndpoint("192.168.0.221"))
        assertEquals("ipv4_private", classifyEndpoint("10.1.2.3"))
        assertEquals("ipv4_private", classifyEndpoint("172.20.0.1"))
        assertEquals("ipv4_other", classifyEndpoint("172.40.0.1"))
        assertEquals("ipv4_cgnat", classifyEndpoint("100.70.1.1"))
        assertEquals("ipv4_link_local", classifyEndpoint("169.254.3.4"))
        assertEquals("ipv6_link_local", classifyEndpoint("fe80::1%wlan0"))
        assertEquals("ipv6_ula", classifyEndpoint("fd12::5"))
        assertEquals("ipv6_other", classifyEndpoint("2a02:8308::1"))
        assertEquals("hostname", classifyEndpoint("MacBook.local"))
        assertEquals("unknown", classifyEndpoint(null))
        assertEquals("hostname", classifyEndpoint("999.1.1.1"))
    }

    @Test fun theLocalAddressIsTakenFromLibcoreConnectErrors() {
        assertEquals("10.18.252.192", localAddressFromConnectError("failed to connect to /192.168.0.221 (port 42458) from /10.18.252.192 (port 60138) after 5000ms"))
        assertEquals("192.168.0.39", localAddressFromConnectError("failed to connect to /192.168.0.221 (port 42458) from /192.168.0.39 (port 36420) after 5000ms: isConnected failed: EHOSTUNREACH (No route to host)"))
        assertEquals("fe80::1", localAddressFromConnectError("failed to connect to /fe80::2 (port 1) from /fe80::1%wlan0 (port 2) after 5000ms"))
        assertNull(localAddressFromConnectError("Connection refused"))
        assertNull(localAddressFromConnectError(null))
    }

    @Test fun theRouteIsOnlyAnExactLocalAddressMatchOtherwiseUnknown() {
        val wifi = NetworkFacts("wifi", listOf("192.168.0.39" to 24, "fe80::1%wlan0" to 64))
        val cell = NetworkFacts("cellular", listOf("10.18.252.192" to 25))
        assertEquals("cellular", routeForLocalAddress("10.18.252.192", listOf(wifi, cell)))
        assertEquals("wifi", routeForLocalAddress("192.168.0.39", listOf(wifi, cell)))
        assertEquals("wifi", routeForLocalAddress("fe80::1", listOf(wifi, cell)))
        assertEquals("unknown", routeForLocalAddress("10.0.0.9", listOf(wifi, cell)))
        assertEquals("unknown", routeForLocalAddress(null, listOf(wifi, cell)))
        assertEquals("unknown", routeForLocalAddress("10.18.252.192", listOf(cell, NetworkFacts("vpn", listOf("10.18.252.192" to 32)))))
    }

    // IPv6 scope (regression: fe80::…%wlan0 was reported as unknown)

    @Test fun scopedLinkLocalLocalAddressMatchesItsWifiNetwork() {
        val wifi = NetworkFacts("wifi", listOf("192.168.0.39" to 24, "fe80::e475:6dff:fe82:25c6%wlan0" to 64))
        val cell = NetworkFacts("cellular", listOf("10.18.252.192" to 25, "fe80::1:2:3:4%rmnet_data0" to 64))
        assertEquals("wifi", routeForLocalAddress("fe80::e475:6dff:fe82:25c6%wlan0", listOf(wifi, cell)))
        assertEquals("cellular", routeForLocalAddress("fe80::1:2:3:4%rmnet_data0", listOf(wifi, cell)))
    }

    @Test fun ipv6WithoutScopeAndInOtherNotationsStillMatches() {
        val wifi = NetworkFacts("wifi", listOf("fe80:0:0:0:e475:6dff:fe82:25c6%wlan0" to 64, "2a02:8308:6092:1c00::39" to 64))
        assertEquals("wifi", routeForLocalAddress("fe80::e475:6dff:fe82:25c6", listOf(wifi)))
        assertEquals("wifi", routeForLocalAddress("FE80::E475:6DFF:FE82:25C6%wlan0", listOf(wifi)))
        assertEquals("wifi", routeForLocalAddress("2a02:8308:6092:1c00:0:0:0:39", listOf(wifi)))
    }

    @Test fun ambiguousUnknownOrNonLiteralAddressesStayUnknown() {
        val wifi = NetworkFacts("wifi", listOf("fe80::1%wlan0" to 64))
        val vpn = NetworkFacts("vpn", listOf("fe80::1%tun0" to 64))
        assertEquals("unknown", routeForLocalAddress("fe80::1%wlan0", listOf(wifi, vpn)))
        assertEquals("unknown", routeForLocalAddress("fe80::99%wlan0", listOf(wifi)))
        assertEquals("unknown", routeForLocalAddress("MacBook.local", listOf(wifi)))
        assertNull(normalizeAddressLiteral("MacBook.local"))
        assertNull(normalizeAddressLiteral("fe80::zz"))
        assertEquals("192.168.0.39", normalizeAddressLiteral(" 192.168.0.39 "))
    }

    @Test fun scopedRouteEvidenceNeverReachesTheExport() {
        val s = shadow()
        val n = s.attemptStarted(mac, RetryTrigger.PRESENCE, classifyEndpoint("fe80::5e:69ba:26bf:fb4a%wlan0"), 0, 1)
        val wifi = NetworkFacts("wifi", listOf("fe80::e475:6dff:fe82:25c6%wlan0" to 64))
        s.attemptRoute(mac, n, AttemptRoute(routeForLocalAddress("fe80::e475:6dff:fe82:25c6%wlan0", listOf(wifi)), "socket_local_address"))
        val json = s.report().toString()
        assertEquals("wifi", last(s).getJSONObject("route").getString("type"))
        assertEquals("ipv6_link_local", last(s).getJSONObject("endpoint").getString("kind"))
        listOf("fe80", "wlan0", "e475", "fb4a").forEach { assertFalse(it, json.contains(it)) }
    }

    // Route evidence only supplements

    @Test fun laterRouteEvidenceNeverDowngradesOrChangesTheResult() {
        val s = shadow()
        val n = s.attemptStarted(mac, RetryTrigger.BACKOFF)
        s.attemptRoute(mac, n, AttemptRoute("wifi", "attempt_path"))
        s.attemptFailed(mac, LinkReason.CONNECT_TIMEOUT, false, n)
        s.attemptRoute(mac, n, AttemptRoute("unknown", "none"))
        s.attemptRoute(mac, n, AttemptRoute("no_path", "attempt_path"))
        s.attemptRoute(mac, n, AttemptRoute("cellular", "attempt_path"))
        assertEquals("wifi", last(s).getJSONObject("route").getString("type"))
        assertEquals("failed", last(s).getString("result"))
        assertTrue(routeShouldReplace(null, AttemptRoute("unknown", "none")))
        assertTrue(routeShouldReplace(AttemptRoute("unknown", "none"), AttemptRoute("wifi", "attempt_path")))
        assertTrue(routeShouldReplace(AttemptRoute("wifi", "attempt_path"), AttemptRoute("ethernet", "connected_path")))
    }

    @Test fun endpointSubnetMembershipIsYesNoOrUnknown() {
        val wifi = NetworkFacts("wifi", listOf("192.168.0.39" to 24))
        assertEquals("yes", endpointOnSubnet("192.168.0.221", wifi))
        assertEquals("no", endpointOnSubnet("192.168.1.5", wifi))
        assertEquals("unknown", endpointOnSubnet("MacBook.local", wifi))
        assertEquals("unknown", endpointOnSubnet("192.168.0.221", null))
        assertEquals(true, ipv4InSubnet("10.18.252.200", "10.18.252.192", 25))
        assertEquals(false, ipv4InSubnet("10.18.253.1", "10.18.252.192", 25))
    }

    @Test fun sessionPseudonymIsStableShortAndNotTheId() {
        val p = sessionPseudonym("3f9c2b6e-1111-2222-3333-444455556666")
        assertEquals(p, sessionPseudonym("3f9c2b6e-1111-2222-3333-444455556666"))
        assertEquals(8, p?.length)
        assertFalse(p!!.startsWith("3f9c2b6e"))
        assertNull(sessionPseudonym(null))
        // Same SHA-256 prefix as macOS sessionPseudonym("session-1"): pseudonyms match across peers.
        assertEquals("84097828", sessionPseudonym("session-1"))
    }
}
