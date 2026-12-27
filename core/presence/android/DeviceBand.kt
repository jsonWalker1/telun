package dev.telun.android

/**
 * Reskin (docs/reskin.md §5.2): what the Mac card and the header say, in the same words as the Mac
 * panel and the notch (DeviceBand.swift).
 */
internal object DeviceBand {
    /** One status line: "Wi‑Fi · secure · 84 %" / "Bluetooth · 84 %" (PROD-57: "Bluetooth only" when chosen) / the attention text. */
    fun statusLine(device: DeviceState): String {
        val item = device.item
        if (!item.isConnected) return item.statusText
        val parts = mutableListOf(if (item.bluetoothOnly) bluetoothLabel(item) else "Wi‑Fi · secure")
        device.battery.current?.let { parts += "${it.level} %${if (it.isCharging) " · charging" else ""}" }
        return parts.joinToString(" · ")
    }

    /** PROD-57: "Bluetooth only" is the mode the user chose; a fallback link without Wi‑Fi is just "Bluetooth". */
    private fun bluetoothLabel(item: DeviceListItem) = if (item.mode == ConnectionMode.BLUETOOTH_ONLY) "Bluetooth only" else "Bluetooth"

    /** The same line for TalkBack, without the separators. */
    fun accessibilityLabel(device: DeviceState): String {
        val item = device.item
        if (!item.isConnected) return "${item.name}, ${item.statusText}"
        val parts = mutableListOf(item.name, if (item.bluetoothOnly) bluetoothLabel(item) else "Wi-Fi, secure")
        device.battery.current?.let { parts += "battery ${it.level} percent${if (it.isCharging) ", charging" else ""}" }
        return parts.joinToString(", ")
    }

    /** The header dot with its words. */
    fun status(connected: Int, attention: Boolean, connecting: Boolean): Pair<InkStatus, String> = when {
        attention && connected == 0 -> InkStatus.NOT_CONNECTED to "Needs attention"
        connecting && connected == 0 -> InkStatus.CONNECTING to "Connecting…"
        connected == 0 -> InkStatus.NOT_CONNECTED to "Not connected"
        connected == 1 -> InkStatus.CONNECTED to "Connected"
        else -> InkStatus.CONNECTED to "$connected connected"
    }

    /** Tile title and the accessible name (which names the Mac), the Mac's labels. */
    fun look(command: DeviceCommand, deviceName: String): Pair<String, String> = when (command) {
        DeviceCommand.CLIPBOARD -> "Clipboard" to "Send the clipboard to $deviceName"
        DeviceCommand.SEND_FILE -> "Send Files" to "Choose files to send to $deviceName"
        DeviceCommand.RING -> "Ring" to "Ring $deviceName"
        DeviceCommand.STOP_RING -> "Stop" to "Stop ringing $deviceName"
        DeviceCommand.PING -> "Ping" to "Play a short alert on $deviceName"
        DeviceCommand.BLUETOOTH_ONLY -> "Bluetooth only" to "Use only Bluetooth with $deviceName" // PROD-57: a toggle tile
    }
}
