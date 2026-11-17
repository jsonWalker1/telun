package dev.bridgey.android

// DEVICE LIST (MD-4, UI layer)
//
// A read-only presentation of the device directory plus the user's selection. It never stores
// devices of its own (the directory is the source), never knows a feature, and never stands in for
// routing: selectedDeviceId only says which device a user action should target.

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
    /** It says it no longer has a pairing with this phone: listed (not connected) with what to do. */
    val forgottenThere: Boolean = false,
    /** It says it lost its own security key: listed (not connected); it shows its user what to do. */
    val identityLostThere: Boolean = false,
) {
    val needsAttention: Boolean get() = blocked || forgottenThere || identityLostThere

    /** The status shown under the name. */
    val statusText: String
        get() = when {
            blocked -> "Not connected · couldn't confirm it's your Mac"
            forgottenThere -> "Needs to be paired again"
            identityLostThere -> "Waiting for $name"
            bluetoothOnly -> "Connected over Bluetooth"
            isConnected -> "Connected"
            else -> "Offline"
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
    /** The connected peer legacy single-peer features currently use (preferredDeviceId routing). */
    val routed: DeviceListItem?,
    /** The user's preferred device (settings), connected or not; null when none is set. */
    val preferredDeviceId: String? = null,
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

    /**
     * The selected peer is routed only as a stand-in: the preferred device is another, unconnected
     * one. Notifications and Mac media follow the preferred device without fallback (MD-9/10), so
     * nothing reaches the selected peer until the user makes it the preferred device.
     */
    val selectedStandsInForPreferred: Boolean
        get() = legacyFeaturesApply && preferredDeviceId != null && preferredDeviceId != routed?.deviceId

    companion object {
        fun make(
            items: List<DeviceListItem>,
            selectedDeviceId: String?,
            routedDeviceId: String?,
            preferredDeviceId: String? = null,
        ) = SelectedDeviceContext(
            selected = items.firstOrNull { it.deviceId == selectedDeviceId && it.isConnected },
            routed = items.firstOrNull { it.deviceId == routedDeviceId && it.isConnected },
            preferredDeviceId = preferredDeviceId,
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
        identityLostThere: Set<String> = emptySet(),
    ): List<DeviceListItem> = entries
        .map {
            val tcp = it.connection == PeerConnectionState.CONNECTED
            val ble = !tcp && it.deviceId in bluetoothLinked
            val connected = tcp || ble
            DeviceListItem(
                it.deviceId, it.name, it.platform, it.kind, connected, bluetoothOnly = ble,
                blocked = !connected && it.deviceId in blocked,
                forgottenThere = !connected && it.deviceId in forgottenThere,
                identityLostThere = !connected && it.deviceId in identityLostThere,
            )
        }
        .filter { !connectedOnly || it.isConnected || it.needsAttention }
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
