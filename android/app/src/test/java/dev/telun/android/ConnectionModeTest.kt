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
}
