package dev.telun.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** PROD-57: connection modes, as on the Mac (ConnectionModeTests.swift). */
class ConnectionModeTest {
    @Test fun `the later change wins and an older different one is answered`() {
        val mine = ConnectionModeState(ConnectionMode.DISCONNECTED, 200)
        assertEquals(ConnectionModeSync.Outcome.ADOPT, ConnectionModeSync.resolve(mine, ConnectionModeState(ConnectionMode.AUTOMATIC, 300)))
        assertEquals(ConnectionModeSync.Outcome.REPLY, ConnectionModeSync.resolve(mine, ConnectionModeState(ConnectionMode.AUTOMATIC, 100)))
        assertEquals(ConnectionModeSync.Outcome.KEEP, ConnectionModeSync.resolve(mine, ConnectionModeState(ConnectionMode.DISCONNECTED, 100)))
        assertEquals(ConnectionModeSync.Outcome.KEEP, ConnectionModeSync.resolve(mine, mine))
    }

    @Test fun `only disconnected mutes the link and only automatic uses wifi`() {
        assertTrue(ConnectionModeSync.linkAllows("notifications.post", ConnectionMode.BLUETOOTH_ONLY))
        assertFalse(ConnectionModeSync.linkAllows("notifications.post", ConnectionMode.DISCONNECTED))
        assertTrue(ConnectionModeSync.linkAllows("link.mode", ConnectionMode.DISCONNECTED))
        assertTrue(ConnectionModeSync.linkAllows("net.hotspot", ConnectionMode.DISCONNECTED))
        assertEquals(listOf(ConnectionMode.AUTOMATIC), ConnectionMode.entries.filter { it.usesWiFi })
    }

    @Test fun `the payload is the same as on the mac and rejects garbage`() {
        val state = ConnectionModeState(ConnectionMode.BLUETOOTH_ONLY, 1_798_000_000_000)
        assertEquals(state, ConnectionModeState.parse(state.payload()))
        assertEquals(state, ConnectionModeState.parse("""{"changedAt":1798000000000,"mode":"bluetooth_only"}""".toByteArray()))
        assertNull(ConnectionModeState.parse("""{"mode":"sideways","changedAt":1}""".toByteArray()))
        assertNull(ConnectionModeState.parse("""{"mode":"automatic","changedAt":-1}""".toByteArray()))
        assertNull(ConnectionModeState.parse(ByteArray(300) { 0x20 }))
    }

    /** Review D1: equal stamps, different modes: both devices end on the more private one. */
    @Test fun aTieConvergesOnTheMorePrivateModeOnBothDevices() {
        val a = ConnectionModeState(ConnectionMode.AUTOMATIC, 500)
        val b = ConnectionModeState(ConnectionMode.DISCONNECTED, 500)
        assertEquals(ConnectionModeSync.Outcome.ADOPT, ConnectionModeSync.resolve(a, b))
        assertEquals(ConnectionModeSync.Outcome.REPLY, ConnectionModeSync.resolve(b, a))
    }

    /** Review F1/L-1: a peer's far-future stamp is capped, and the user's next change still wins. */
    @Test fun aSkewedOrHostileClockNeverPinsAMode() {
        val now = 1_735_300_000_000L
        val adopted = ConnectionModeSync.bounded(ConnectionModeState(ConnectionMode.DISCONNECTED, Long.MAX_VALUE), now)
        assertEquals(now + ConnectionModeSync.MAX_CLOCK_SKEW_MS, adopted.changedAt)
        val connect = ConnectionModeState(ConnectionMode.AUTOMATIC, ConnectionModeSync.stamp(adopted, now))
        assertEquals(ConnectionModeSync.Outcome.ADOPT, ConnectionModeSync.resolve(adopted, connect)) // the peer adopts the Connect
        assertEquals(Long.MAX_VALUE, ConnectionModeSync.stamp(ConnectionModeState(ConnectionMode.AUTOMATIC, Long.MAX_VALUE), now)) // no overflow
    }

    /** The shared vector (also in ConnectionModeTests.swift) and the Bluetooth "off" payload. */
    @Test fun theSharedPayloadVectorAndOffParse() {
        assertEquals(ConnectionModeState(ConnectionMode.DISCONNECTED, 1_735_300_000_000L),
            ConnectionModeState.parse("""{"mode":"disconnected","changedAt":1735300000000}""".toByteArray()))
        assertEquals("""{"status":"off"}""", ConnectionModeState.turnedOffPayload().toString(Charsets.UTF_8))
        assertNull(ConnectionModeState.parse(ConnectionModeState.turnedOffPayload())) // "off" is never a mode
    }

    /** U3: kept across restarts, forget, a corrupt entry skipped; the user's change is stamped past an adopted one. */
    @Test fun theStoreKeepsModesAcrossRestartsAndStampsPastAdopted() {
        val prefs = InMemoryPreferences()
        prefs.edit().putString("connection_modes", """{"a":{"mode":"disconnected","changedAt":9000},"b":{"mode":"weird"}}""").apply()
        val store = ConnectionModeStore(prefs)
        assertEquals(ConnectionModeState(ConnectionMode.DISCONNECTED, 9000), store.state("a"))
        assertEquals(ConnectionModeState.INITIAL, store.state("b"))
        assertEquals(9001, store.setByUser("a", ConnectionMode.AUTOMATIC, now = 10).changedAt)
        assertEquals(ConnectionMode.AUTOMATIC, ConnectionModeStore(prefs).mode("a"))
        store.forget("a")
        assertEquals(ConnectionModeState.INITIAL, ConnectionModeStore(prefs).state("a"))
        val (outcome, _) = store.resolveRemote("c", ConnectionModeState(ConnectionMode.BLUETOOTH_ONLY, 5))
        assertEquals(ConnectionModeSync.Outcome.ADOPT, outcome)
        assertEquals(ConnectionMode.BLUETOOTH_ONLY, store.mode("c"))
    }
}
