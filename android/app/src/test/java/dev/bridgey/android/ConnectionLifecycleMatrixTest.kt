package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * CONNECTION LIFECYCLE TEST MATRIX V1 - pure state-transition tests of PeerSessionManager (the
 * duplicate rule shared by both platforms). They document what the CURRENT logic does for the
 * stale-session and simultaneous-reconnect scenarios (CON-04, CON-05, CON-06). No sockets and no
 * network: they do not simulate packet loss, only the order in which each side identifies and
 * authenticates connections. A test that passes here means "this is today's behavior", not "this
 * behavior is desired".
 */
class ConnectionLifecycleMatrixTest {
    private class FakeSession(val label: String)

    private val phone = "25b15cab-0000-4000-8000-000000000000" // lower id: preferred initiator
    private val mac = "ff185f1a-0000-4000-8000-000000000000"

    /** CON-04 / CON-06: the rejection depends only on the phase, never on whether the old session still receives data. */
    @Test fun aConnectedSessionRejectsEveryNewConnectionUntilItIsRemoved() {
        val onPhone = PeerSessionManager<FakeSession>(phone)
        val stale = FakeSession("old session (the Mac already declared it dead)")
        onPhone.addPending(stale, true, mac)
        assertEquals(PeerIdentifyResult.IDENTIFIED, onPhone.identify(stale, mac).result)
        assertTrue(onPhone.markConnected(stale))

        // Every Mac reconnect while the phone still holds the old CONNECTED session is refused.
        repeat(5) { n ->
            val retry = FakeSession("mac retry $n")
            onPhone.addPending(retry, false, null)
            assertEquals(PeerIdentifyResult.REJECTED_DUPLICATE, onPhone.identify(retry, mac).result)
            assertNull(onPhone.remove(retry)) // closing the rejected socket leaves the old session in place
            assertSame(stale, onPhone.session(mac))
        }

        // Only the phone's own end of the old session (heartbeat timeout, EOF, read error, onLost) unblocks it.
        assertEquals(mac, onPhone.remove(stale))
        val next = FakeSession("mac retry after the phone's own detection")
        onPhone.addPending(next, false, null)
        assertEquals(PeerIdentifyResult.IDENTIFIED, onPhone.identify(next, mac).result)
    }

    /**
     * CON-05, the narrow interleaving: the phone completes authentication on the Mac's connection
     * (conn2) while the Mac has not yet received the phone's confirm, and the phone's own dial
     * (conn1) reaches the Mac in that window. The Mac prefers the lower-id initiator and displaces
     * conn2; the phone keeps conn2 because it is already CONNECTED and rejects conn1. Each side
     * then holds a different connection and each closes the one the other kept.
     */
    @Test fun aSimultaneousReconnectCanLeaveEachSideHoldingADifferentConnection() {
        val onPhone = PeerSessionManager<FakeSession>(phone)
        val onMac = PeerSessionManager<FakeSession>(mac)
        val conn1AtPhone = FakeSession("conn1 phone->mac @phone")
        val conn1AtMac = FakeSession("conn1 phone->mac @mac")
        val conn2AtMac = FakeSession("conn2 mac->phone @mac")
        val conn2AtPhone = FakeSession("conn2 mac->phone @phone")
        onPhone.addPending(conn1AtPhone, true, mac)
        onMac.addPending(conn2AtMac, true, phone)

        // conn2 is identified on both sides and becomes CONNECTED on the phone first.
        onPhone.addPending(conn2AtPhone, false, null)
        assertEquals(PeerIdentifyResult.IDENTIFIED, onPhone.identify(conn2AtPhone, mac).result)
        assertEquals(PeerIdentifyResult.IDENTIFIED, onMac.identify(conn2AtMac, phone).result)
        assertTrue(onPhone.markConnected(conn2AtPhone))

        // conn1 (phone-initiated, the preferred initiator) reaches the Mac before the phone's confirm on conn2.
        onMac.addPending(conn1AtMac, false, null)
        val atMac = onMac.identify(conn1AtMac, phone)
        assertEquals(PeerIdentifyResult.IDENTIFIED, atMac.result)
        assertSame(conn2AtMac, atMac.displaced)

        // The phone answers conn1 only after identifying it - and rejects it, conn2 being CONNECTED.
        assertEquals(PeerIdentifyResult.REJECTED_DUPLICATE, onPhone.identify(conn1AtPhone, mac).result)

        // Split: each side holds a different connection.
        assertSame(conn2AtPhone, onPhone.session(mac))
        assertSame(conn1AtMac, onMac.session(phone))

        // The Mac closes the displaced conn2 and the phone closes the rejected conn1: both end with no session.
        assertEquals(mac, onPhone.remove(conn2AtPhone))
        assertEquals(phone, onMac.remove(conn1AtMac))
        assertEquals(PeerConnectionState.OFFLINE, onPhone.state(mac))
        assertEquals(PeerConnectionState.OFFLINE, onMac.state(phone))
    }

    /** CON-05, the common ordering: both dials are still handshaking - both sides keep the phone's dial. */
    @Test fun aSimultaneousReconnectWhileBothHandshakeConvergesOnThePhonesDial() {
        val onPhone = PeerSessionManager<FakeSession>(phone)
        val onMac = PeerSessionManager<FakeSession>(mac)
        val conn1AtPhone = FakeSession("conn1@phone")
        val conn1AtMac = FakeSession("conn1@mac")
        val conn2AtMac = FakeSession("conn2@mac")
        val conn2AtPhone = FakeSession("conn2@phone")
        onPhone.addPending(conn1AtPhone, true, mac)
        onMac.addPending(conn2AtMac, true, phone)
        onPhone.addPending(conn2AtPhone, false, null)
        onMac.addPending(conn1AtMac, false, null)
        assertEquals(PeerIdentifyResult.IDENTIFIED, onPhone.identify(conn2AtPhone, mac).result)
        assertEquals(PeerIdentifyResult.IDENTIFIED, onMac.identify(conn1AtMac, phone).result)
        val phoneAnswer = onPhone.identify(conn1AtPhone, mac)
        assertEquals(PeerIdentifyResult.IDENTIFIED, phoneAnswer.result)
        assertSame(conn2AtPhone, phoneAnswer.displaced)
        assertEquals(PeerIdentifyResult.REJECTED_DUPLICATE, onMac.identify(conn2AtMac, phone).result)
        assertSame(conn1AtPhone, onPhone.session(mac))
        assertSame(conn1AtMac, onMac.session(phone))
    }

    /** CON-04 on the Mac side: without negotiated heartbeat support the Mac never expires a silent session. */
    @Test fun heartbeatExpiryDiffersBetweenPlatformsWhenSupportWasNeverNegotiated() {
        // Android: a 90 s ceiling (Reliability.kt). macOS heartbeatExpired returns false while
        // unsupported (macos/Sources/BridgeyMac/Reliability.swift, asserted by
        // ReliabilityTests.testHeartbeatTimeoutRequiresNegotiatedSupport).
        assertTrue(heartbeatExpired(supported = false, lastReceivedAtMillis = 0, nowMillis = 90_000))
        assertEquals(false, heartbeatExpired(supported = false, lastReceivedAtMillis = 0, nowMillis = 89_999))
    }
}
