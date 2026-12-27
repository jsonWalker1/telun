package dev.telun.android

// DEVICE LIST (MD-4, UI layer)
//
// A read-only presentation of the device directory plus the user's selection. It never stores
// devices of its own (the directory is the source), never knows a feature, and never stands in for
// routing: selectedDeviceId only says which device a user action should target.

/** Multi-Mac attention as a Mac's row says it; shown only while two or more Macs are paired. */
internal enum class PhoneAlerts { NOT_SHOWN, HERE, OFF }

internal data class DeviceListItem(
    val deviceId: String,
    val name: String,
    val platform: DevicePlatform,
    val kind: DeviceKind,
    val isConnected: Boolean,
    /** BLE CONTROL PLANE: reachable only over its authenticated BLE link (no TCP session) - still paired and connected. */
    val bluetoothOnly: Boolean = false,
    /** It proved a security key other than its pin: listed (not connected) so it does not just vanish. */
    val blocked: Boolean = false,
    /** It may no longer have a pairing with this phone (or, with [forgotThisPhone], said so): listed (not connected) with what to do. */
    val forgottenThere: Boolean = false,
    /** TLS-30: it said over its authenticated session that it forgot this phone. */
    val forgotThisPhone: Boolean = false,
    /** It says it lost its own security key: listed (not connected); it shows its user what to do. */
    val identityLostThere: Boolean = false,
    /** Phone alerts are on this Mac now (the attention Mac), or turned off for it. */
    val alerts: PhoneAlerts = PhoneAlerts.NOT_SHOWN,
    /** PROD-57: the connection mode chosen on either device, and whether the Mac chose it ("Disconnected on <Mac>"). */
    val mode: ConnectionMode = ConnectionMode.AUTOMATIC,
    val modeByPeer: Boolean = false,
) {
    val needsAttention: Boolean get() = blocked || forgottenThere || identityLostThere

    /** TLS-30 (ux 2026-12-13): a guess from refused connections, shown quieter than a fact and never with Forget. */
    val isHint: Boolean get() = forgottenThere && !forgotThisPhone && !blocked

    /** What the attention card says (ux 2026-12-13). The Mac forgot this phone, so it has no Re-pair entry: it starts with Pair New Phone…. */
    val attentionDetail: String
        get() = when {
            blocked ->
                "${ProductName.DISPLAY} stopped a connection from a device using this name because it couldn't confirm it's the $name you paired. " +
                    "Nothing was shared and your settings are unchanged."
            forgotThisPhone ->
                "$name forgot this phone, so it won't connect. To use them together again, click Pair New Phone… on $name, then tap Re-pair $name here and scan the code."
            forgottenThere ->
                "$name isn't accepting connections from this phone. If you forgot this phone on $name, click Pair New Phone… there, then tap Re-pair $name here. " +
                    "Otherwise, ${ProductName.DISPLAY} keeps trying."
            else -> "Open ${ProductName.DISPLAY} on $name and follow the steps there. Nothing to do on this phone yet."
        }

    /** The status shown under the name. */
    val statusText: String
        get() = when {
            blocked -> "Not connected · couldn't confirm it's your Mac"
            forgotThisPhone -> "Forgot this phone"
            forgottenThere -> "May need to be paired again"
            identityLostThere -> "Waiting for $name"
            mode == ConnectionMode.DISCONNECTED -> if (modeByPeer) "Disconnected on $name" else "Disconnected"
            alerts == PhoneAlerts.HERE && isConnected -> if (bluetoothOnly) "Alerts here · Bluetooth" else "Alerts here"
            else -> listOfNotNull(
                when {
                    bluetoothOnly && mode == ConnectionMode.BLUETOOTH_ONLY -> "Bluetooth only"
                    bluetoothOnly -> "Connected over Bluetooth"
                    isConnected -> "Connected"
                    else -> "Offline"
                },
                "Alerts off".takeIf { alerts == PhoneAlerts.OFF },
            ).joinToString(" · ")
        }

    /** "Android · Phone", "macOS · Computer"; empty when nothing is known. */
    val detail: String
        get() = listOfNotNull(
            when (platform) {
                DevicePlatform.ANDROID -> "Android"
                DevicePlatform.MACOS -> "macOS"
                DevicePlatform.UNKNOWN -> null
            },
            when (kind) {
                DeviceKind.PHONE -> "Phone"
                DeviceKind.TABLET -> "Tablet"
                DeviceKind.COMPUTER -> "Computer"
                DeviceKind.UNKNOWN -> null
            },
        ).joinToString(" · ")
}

/**
 * The selected peer as the UI shows it, kept apart from the legacy routed peer (MD-4b).
 * Peer-centric: no device is "main"; the routed peer only matters to features that still use the
 * single-peer compatibility routing.
 */
internal data class SelectedDeviceContext(
    /** The peer the user is looking at; null when nothing is selected. */
    val selected: DeviceListItem?,
    /** The connected peer legacy single-peer features currently use (the user's choice, else the earliest). */
    val routed: DeviceListItem?,
) {
    /**
     * Legacy feature state (telemetry, media, calls, files, clipboard, links, screen share) belongs
     * to the routed peer. It may be shown under the selected peer only when they are the same peer.
     */
    val legacyFeaturesApply: Boolean
        get() = selected != null && routed != null && selected.deviceId == routed.deviceId

    /** The routed peer when it is a different peer than the selected one, null otherwise. */
    val legacyFeaturesUseOtherPeer: DeviceListItem?
        get() = routed?.takeIf { it.deviceId != selected?.deviceId }

    companion object {
        fun make(
            items: List<DeviceListItem>,
            selectedDeviceId: String?,
            routedDeviceId: String?,
        ) = SelectedDeviceContext(
            selected = items.firstOrNull { it.deviceId == selectedDeviceId && it.isConnected },
            routed = items.firstOrNull { it.deviceId == routedDeviceId && it.isConnected },
        )
    }
}

/** Which device a feature action targets. Always an explicit device, never "the routed one". */
internal sealed interface DeviceTarget {
    data class Device(val deviceId: String) : DeviceTarget
    /** Several eligible devices and no eligible selection: the user picks one. */
    data class Choose(val deviceIds: List<String>) : DeviceTarget
    data object None : DeviceTarget
}

internal object DeviceList {
    /**
     * Connected devices first, then the directory's stable order (name, then deviceId). [blocked] devices
     * (they proved a key other than their pin) stay listed, marked, never connected. [bluetoothLinked]
     * devices (authenticated BLE link, BLE control plane) are listed even without a TCP session,
     * marked `bluetoothOnly`. One entry per device, never a duplicate.
     */
    fun items(
        entries: List<DeviceDirectoryEntry>,
        connectedOnly: Boolean = true,
        bluetoothLinked: Set<String> = emptySet(),
        blocked: Set<String> = emptySet(),
        forgottenThere: Set<String> = emptySet(),
        forgotThisPhone: Set<String> = emptySet(),
        identityLostThere: Set<String> = emptySet(),
        modes: Map<String, ConnectionMode> = emptyMap(),
        modesByPeer: Set<String> = emptySet(),
    ): List<DeviceListItem> = entries
        .map {
            val mode = modes[it.deviceId] ?: ConnectionMode.AUTOMATIC
            val tcp = it.connection == PeerConnectionState.CONNECTED
            // TLS-30: a Mac that said it forgot this phone is not "connected over Bluetooth" (its link is closed; it must show what to do).
            val ble = !tcp && it.deviceId in bluetoothLinked && it.deviceId !in forgotThisPhone
            // PROD-57: a Disconnected Mac is not connected, whatever its muted link does; it stays listed (Connect).
            val connected = (tcp || ble) && mode != ConnectionMode.DISCONNECTED
            DeviceListItem(
                it.deviceId, it.name, it.platform, it.kind, connected, bluetoothOnly = ble && connected,
                mode = mode, modeByPeer = it.deviceId in modesByPeer,
                blocked = !connected && it.deviceId in blocked,
                forgottenThere = !connected && (it.deviceId in forgottenThere || it.deviceId in forgotThisPhone),
                forgotThisPhone = !connected && it.deviceId in forgotThisPhone,
                identityLostThere = !connected && it.deviceId in identityLostThere,
            )
        }
        .filter { !connectedOnly || it.isConnected || it.needsAttention || it.mode != ConnectionMode.AUTOMATIC }
        .sortedBy { if (it.isConnected) 0 else 1 } // stable: keeps the directory order within each group

    /**
     * Keeps a selection only while that device is still listed and connected. When it goes away,
     * the only remaining connected device is selected (unambiguous); otherwise nothing is.
     */
    fun reconcile(selected: String?, items: List<DeviceListItem>): String? {
        val connected = items.filter { it.isConnected }
        if (selected != null && connected.any { it.deviceId == selected }) return selected
        return connected.singleOrNull()?.deviceId
    }

    /**
     * The target of an action among [eligible] devices (already filtered by applicability): the
     * selection if it is eligible, else the only eligible device, else the user chooses.
     */
    fun target(selected: String?, eligible: List<String>): DeviceTarget = when {
        selected != null && selected in eligible -> DeviceTarget.Device(selected)
        eligible.size == 1 -> DeviceTarget.Device(eligible.single())
        eligible.isEmpty() -> DeviceTarget.None
        else -> DeviceTarget.Choose(eligible)
    }
}
