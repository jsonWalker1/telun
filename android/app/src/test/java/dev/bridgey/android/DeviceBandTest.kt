package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Reskin: the phone's Mac card says the same as the Mac panel and the notch. */
class DeviceBandTest {
    private fun device(connected: Boolean = true, bluetoothOnly: Boolean = false, battery: Metric<RemoteBatteryStatus> = Metric.Off,
                       forgottenThere: Boolean = false) = DeviceState(
        item = DeviceListItem("m", "MacBook Air", DevicePlatform.MACOS, DeviceKind.COMPUTER, isConnected = connected,
                              bluetoothOnly = bluetoothOnly, forgottenThere = forgottenThere),
        canRepair = false, isRouted = true, bluetoothNote = null, battery = battery,
        storage = Metric.Off, memory = Metric.Off, cpu = Metric.Off, temperature = Metric.Off,
    )

    @Test
    fun oneLineForWifiAndBluetoothWithBattery() {
        assertEquals("Wi‑Fi · secure · 84 %", DeviceBand.statusLine(device(battery = Metric.Value(RemoteBatteryStatus(84, false)))))
        assertEquals("Bluetooth only · 40 % · charging", DeviceBand.statusLine(device(bluetoothOnly = true, battery = Metric.Value(RemoteBatteryStatus(40, true)))))
        assertEquals("May need to be paired again", DeviceBand.statusLine(device(connected = false, forgottenThere = true)))
    }

    @Test
    fun talkBackReadsOneSentence() {
        assertEquals("MacBook Air, Wi-Fi, secure, battery 84 percent", DeviceBand.accessibilityLabel(device(battery = Metric.Value(RemoteBatteryStatus(84, false)))))
    }

    @Test
    fun headerSaysHowManyAreConnected() {
        assertEquals("Not connected", DeviceBand.status(0, attention = false, connecting = false).second)
        assertEquals("2 connected", DeviceBand.status(2, attention = true, connecting = false).second)
        assertEquals(InkStatus.CONNECTING, DeviceBand.status(0, attention = false, connecting = true).first)
    }

    @Test
    fun everyCommandNamesItsMac() {
        for (command in DeviceCommand.entries) assertTrue(DeviceBand.look(command, "MacBook Air").second.contains("MacBook Air"))
    }
}
