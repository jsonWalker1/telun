package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException
import java.net.ServerSocket

class ReconnectTimingTest {
    @Test fun `the backoff doubles and stops at thirty seconds`() {
        assertEquals(listOf(1_000L, 2_000L, 4_000L, 8_000L, 16_000L, 30_000L, 30_000L), (0..6).map(::reconnectDelayMillis))
        assertEquals(1_000L, reconnectDelayMillis(-5))
        assertEquals(30_000L, reconnectDelayMillis(Int.MAX_VALUE))
    }

    @Test fun `a peer with heartbeats expires after thirty seconds`() {
        assertFalse(heartbeatExpired(true, lastReceivedAtMillis = 0, nowMillis = 29_999))
        assertTrue(heartbeatExpired(true, lastReceivedAtMillis = 0, nowMillis = 30_000))
    }

    @Test fun `a peer without them gets ninety seconds, not forever`() {
        assertFalse(heartbeatExpired(false, lastReceivedAtMillis = 0, nowMillis = 89_999))
        assertTrue(heartbeatExpired(false, lastReceivedAtMillis = 0, nowMillis = 90_000))
        assertTrue(heartbeatExpired(false, lastReceivedAtMillis = 0, nowMillis = Long.MAX_VALUE))
    }

    @Test fun `a new session is not expired at once`() {
        val now = 1_000_000L
        assertFalse(heartbeatExpired(true, now, now))
        assertFalse(heartbeatExpired(false, now, now))
    }

    @Test fun `network loss acts at once the first time and then only after the debounce`() {
        assertTrue(shouldActOnNetworkLoss(lastHandledElapsedMs = 0, nowMillis = 500_000))
        assertFalse(shouldActOnNetworkLoss(lastHandledElapsedMs = 100_000, nowMillis = 102_999))
        assertTrue(shouldActOnNetworkLoss(lastHandledElapsedMs = 100_000, nowMillis = 103_000))
    }

    @Test fun `connecting works against a listening server`() {
        ServerSocket(0).use { server ->
            connectWithTimeout("127.0.0.1", server.localPort, timeoutMillis = 2_000).use { assertTrue(it.isConnected) }
        }
    }

    @Test fun `connecting to nothing throws`() {
        val unused = ServerSocket(0).use { it.localPort }
        assertThrows(IOException::class.java) { connectWithTimeout("127.0.0.1", unused, timeoutMillis = 2_000) }
    }
}
