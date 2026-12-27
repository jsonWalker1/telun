package dev.telun.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** PROD-57 (ux 2026-12-27): how each connection mode reads in the device list. */
class ConnectionModeUiTest {
    private fun entry(id: String, connected: Boolean) = DeviceDirectoryEntry(
        id, "MacBook", true, if (connected) PeerConnectionState.CONNECTED else PeerConnectionState.OFFLINE,
        null, DevicePlatform.MACOS, DeviceKind.COMPUTER, false,
    )

    @Test fun aDisconnectedMacIsListedWithConnectNeverAsConnected() {
        val mine = DeviceList.items(listOf(entry("a", connected = false)), bluetoothLinked = setOf("a"), modes = mapOf("a" to ConnectionMode.DISCONNECTED)).single()
        assertFalse(mine.isConnected)
        assertFalse(mine.bluetoothOnly)
        assertEquals("Disconnected", mine.statusText)
        val theirs = DeviceList.items(listOf(entry("a", connected = false)), modes = mapOf("a" to ConnectionMode.DISCONNECTED), modesByPeer = setOf("a")).single()
        assertEquals("Disconnected on MacBook", theirs.statusText)
    }

    @Test fun bluetoothOnlyIsSaidAsChosenAndAutomaticOverBluetoothIsNot() {
        val chosen = DeviceList.items(listOf(entry("a", connected = false)), bluetoothLinked = setOf("a"), modes = mapOf("a" to ConnectionMode.BLUETOOTH_ONLY)).single()
        assertTrue(chosen.isConnected)
        assertEquals("Bluetooth only", chosen.statusText)
        val fallback = DeviceList.items(listOf(entry("a", connected = false)), bluetoothLinked = setOf("a")).single()
        assertEquals("Connected over Bluetooth", fallback.statusText)
        assertFalse(bluetoothOnlyNote("MacBook", capabilitiesKnown = true).contains("same Wi-Fi")) // ux: never a wrong instruction
    }
}
