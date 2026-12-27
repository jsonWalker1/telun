package dev.telun.android

import dev.telun.core.discovery.DiscoveredPeer
import dev.telun.core.discovery.NsdDiscoveryService
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.merge

// APP STATE MODEL (roadmap phase 2, docs/ui-state-model.md)
//
// One read-only snapshot of what the dashboard shows, projected from what PairingCoordinator already
// computes. It owns no pairing, crypto, handshake or transport logic and decides no routing: the
// projector only combines the core's own answers. Step 1: devices, connection, telemetry, attention
// and nearby devices. Step 2: the card's commands. Step 3: transfers, this phone's ringing and
// one-off notices. Step 4: Settings (paired devices), the share sheet's recipients and screen
// sharing. The QR pairing screen keeps reading the core's QR flow (as the Mac's QR window). OS
// permissions are the activity's own state, not the core's, and stay there.

/** A command on one device's card. What it does is [AppActions]' job. */
internal enum class DeviceCommand {
    CLIPBOARD, SEND_FILE, PING, RING, STOP_RING,
    /** PROD-57: a toggle tile, Bluetooth only on/off for this Mac (shown only if the user added it in Settings ▸ Quick actions). */
    BLUETOOTH_ONLY,
}

/** A telemetry value as the dashboard shows it: not offered, offered but not received yet, or received. */
internal sealed interface Metric<out T> {
    data object Off : Metric<Nothing>
    data object Waiting : Metric<Nothing>
    data class Value<T>(val value: T) : Metric<T>
}

internal val <T> Metric<T>.current: T? get() = (this as? Metric.Value<T>)?.value
internal val Metric<*>.isOff: Boolean get() = this == Metric.Off

internal data class DeviceState(
    /** Identity, platform and connection as the device list shows them (directory + link + trust marks). */
    val item: DeviceListItem,
    val canRepair: Boolean,
    val isRouted: Boolean,
    /** The card's Bluetooth note; null unless the device is reachable over its BLE link alone. */
    val bluetoothNote: String?,
    val battery: Metric<RemoteBatteryStatus>,
    val storage: Metric<RemoteStorageStatus>,
    val memory: Metric<RemoteMemoryStatus>,
    val cpu: Metric<RemoteCpuStatus>,
    val temperature: Metric<RemoteTemperatureStatus>,
    /**
     * Features that still use the routed peer belong to this card: it is the connected routed peer,
     * or (BLE CONTROL PLANE) reachable over its BLE link alone.
     */
    val carriesLegacyFeatures: Boolean = false,
    /** The card's commands (applicability, BLE link features, grants and ringing applied). */
    val commands: Set<DeviceCommand> = emptySet(),
    /** Legacy card with none of its commands offered: say they are turned off somewhere. */
    val quickActionsTurnedOff: Boolean = false,
    /** "Send copied link" goes to this Mac (PairingCoordinator.shownOnCard(WEB_HANDOFF)). */
    val takesWebLinks: Boolean = false,
) {
    val id: String get() = item.deviceId
}

internal sealed interface PairingFlow {
    data object Idle : PairingFlow
    data class Connecting(val peerName: String) : PairingFlow
    data class Failed(val message: String) : PairingFlow
}

internal data class StillPairedDevice(val deviceId: String, val name: String)

/** A paired device as Settings lists it. */
/** Which Mac phone alerts go to and how the user steers it (Settings > Devices > [Mac]). */
internal data class PhoneAlertsControl(
    val auto: Boolean,
    val targetDeviceId: String?,
    val chosenByUser: Boolean,
    val onCall: Boolean,
    /** The Macs waiting for the user to allow turning automatic switching off (never offered during a call). */
    val requests: List<String>,
)

internal data class PairedDevice(
    val id: String,
    val name: String,
    /** QR Pairing v1 R1: "Re-pair <Mac>" is offered for this pin. */
    val canRepair: Boolean,
    /** Features the connected Mac turned off on its side. */
    val offRemotely: Set<TelunFeature>,
)

/** A device the share sheet can send to now. */
internal data class ShareTarget(val deviceId: String, val name: String)

/** Short status lines after a user action and the Bluetooth-only Wi-Fi notice (the core words them). */
internal data class Notices(
    val clipboard: String? = null,
    val ping: String? = null,
    /** A feature that needs the network was used while only the BLE link is up. */
    val wifiRequired: String? = null,
)

internal data class AppState(
    /** This phone's own key is lost (Reset identity is the way out). */
    val identityLost: Boolean = false,
    val pairingFlow: PairingFlow = PairingFlow.Idle,
    /** Connected devices first, then those that need attention (DeviceList order). */
    val devices: List<DeviceState> = emptyList(),
    /** Names to pair again after Reset identity. */
    val devicesToPairAgain: List<String> = emptyList(),
    /** Macs that still list this phone from an old pairing. */
    val stillPairedThere: List<StillPairedDevice> = emptyList(),
    /** Discovered devices that are neither connected nor listed under Needs attention. */
    val nearby: List<DiscoveredPeer> = emptyList(),
    val trustedDeviceIds: Set<String> = emptySet(),
    /** Names of every device in the directory, also offline ones. */
    val knownDeviceNames: Map<String, String> = emptyMap(),
    /** File transfers, newest first. */
    val transfers: List<FileTransferState> = emptyList(),
    /** Files received from Macs, newest first (Home's Recently Received). */
    val recentFiles: List<RecentFile> = emptyList(),
    /** A Mac asked this phone to ring (Find). */
    val phoneRinging: Boolean = false,
    val notices: Notices = Notices(),
    val pairedDevices: List<PairedDevice> = emptyList(),
    /** The device of today's single connected session (features routed by settings). */
    val sessionDeviceId: String? = null,
    /** Features the session's Mac turned off on its side. */
    val sessionRemoteOff: Set<TelunFeature> = emptySet(),
    /** Share sheet recipients: devices that take files / text now, and those that take a web link. */
    val fileTargets: List<ShareTarget> = emptyList(),
    val textTargets: List<ShareTarget> = emptyList(),
    val webHandoffTargets: Set<String> = emptySet(),
    /** This phone's screen is being shared now. */
    val screenSharing: Boolean = false,
    /** Phone alerts control (OD-29); null while fewer than two Macs are paired. */
    val phoneAlerts: PhoneAlertsControl? = null,
) {
    val transferActive: Boolean get() = transfers.any { it.active }

    val connectedDevices: List<DeviceState> get() = devices.filter { it.item.isConnected }
    val attentionDevices: List<DeviceState> get() = devices.filter { !it.item.isConnected && it.item.needsAttention }
    val routedDeviceId: String? get() = devices.firstOrNull { it.isRouted }?.id

    fun device(deviceId: String): DeviceState? = devices.firstOrNull { it.id == deviceId }
}

/** Everything the projector reads, as plain values taken from the core at one moment. */
internal data class CoreSnapshot(
    val directory: List<DeviceDirectoryEntry> = emptyList(),
    /** Multi-Mac attention: the Mac phone alerts go to now (PairingCoordinator.attentionDeviceId). */
    val attentionDeviceId: String? = null,
    val attentionAuto: Boolean = true,
    val attentionManual: Boolean = false,
    val attentionOnCall: Boolean = false,
    /** Macs that asked to turn automatic switching off and wait for this phone's user (R-SET1). */
    val attentionRequests: Set<String> = emptySet(),
    /** Paired devices this phone sends no phone alerts to (their notifications grant is off). */
    val alertsOff: Set<String> = emptySet(),
    val bluetoothLinked: Set<String> = emptySet(),
    /** PROD-57: each Mac's connection mode and the Macs whose mode the Mac itself chose. */
    val connectionModes: Map<String, ConnectionMode> = emptyMap(),
    val modesByPeer: Set<String> = emptySet(),
    /** PROD-57: the quick-action tiles the user hid (Settings ▸ Quick actions). */
    val hiddenQuickActions: Set<DeviceCommand> = setOf(DeviceCommand.BLUETOOTH_ONLY), // as TelunSettings.DEFAULT_HIDDEN_QUICK_ACTIONS
    val blocked: Set<String> = emptySet(),
    val forgottenThere: Set<String> = emptySet(),
    val forgotThisPhone: Set<String> = emptySet(),
    val identityLostThere: Set<String> = emptySet(),
    val identityLost: Boolean = false,
    val pairingState: PairingState = PairingState.Idle,
    val devicesToPairAgain: List<String> = emptyList(),
    val stillPairedThere: Map<String, String> = emptyMap(),
    val trustedDeviceIds: Set<String> = emptySet(),
    val repairable: Set<String> = emptySet(),
    val linkCapabilitiesKnown: Set<String> = emptySet(),
    val telemetry: Map<String, DeviceTelemetry> = emptyMap(),
    /** deviceId -> metrics this phone may show for it (PairingCoordinator.isTelemetryAvailable). */
    val telemetryAllowed: Map<String, Set<TelemetryMetric>> = emptyMap(),
    /** PairingCoordinator.offeredTo(CLIPBOARD, id). */
    val clipboardOffered: Set<String> = emptySet(),
    /** PairingCoordinator.shownOnCard(FILES, id). */
    val filesShown: Set<String> = emptySet(),
    /** PairingCoordinator.targets(PING) / targets(FIND_DEVICE). */
    val pingTargets: Set<String> = emptySet(),
    val findTargets: Set<String> = emptySet(),
    /** PairingCoordinator.shownOnCard(PING, id): a Bluetooth-only Mac keeps Ping from its last session. */
    val pingShown: Set<String> = emptySet(),
    /** Macs Find is ringing now. */
    val remoteRinging: Set<String> = emptySet(),
    val webLinksShown: Set<String> = emptySet(),
    val fileTransfers: Map<String, FileTransferState> = emptyMap(),
    val recentFiles: List<RecentFile> = emptyList(),
    val phoneRinging: Boolean = false,
    val notices: Notices = Notices(),
    val trustedDevices: List<TrustedDevice> = emptyList(),
    val remoteFeatures: Map<TelunFeature, Boolean> = emptyMap(),
    val fileTargets: List<ShareTarget> = emptyList(),
    val textTargets: List<ShareTarget> = emptyList(),
    val webHandoffTargets: Set<String> = emptySet(),
    val screenSharing: Boolean = false,
    val discovered: List<DiscoveredPeer> = emptyList(),
)

internal object AppStateProjector {
    fun project(core: CoreSnapshot): AppState {
        val items = DeviceList.items(
            core.directory,
            bluetoothLinked = core.bluetoothLinked,
            blocked = core.blocked,
            forgottenThere = core.forgottenThere,
            forgotThisPhone = core.forgotThisPhone,
            identityLostThere = core.identityLostThere,
            modes = core.connectionModes,
            modesByPeer = core.modesByPeer,
        ).let { items -> withPhoneAlerts(items, core) }
        val routed = core.directory.firstOrNull { it.isRouted }?.deviceId
        val shown = items.map { it.deviceId }.toSet()
        return AppState(
            identityLost = core.identityLost,
            pairingFlow = when (val state = core.pairingState) {
                is PairingState.Idle, is PairingState.Connected -> PairingFlow.Idle
                is PairingState.Connecting -> PairingFlow.Connecting(state.peerName)
                is PairingState.Failed -> PairingFlow.Failed(state.message)
            },
            devices = items.map { device(it, core, isRouted = it.deviceId == routed) },
            devicesToPairAgain = core.devicesToPairAgain,
            stillPairedThere = core.stillPairedThere.map { (id, name) -> StillPairedDevice(id, name) },
            nearby = nearbyWithoutGhosts(core.discovered, shown),
            trustedDeviceIds = core.trustedDeviceIds,
            knownDeviceNames = core.directory.associate { it.deviceId to it.name },
            transfers = core.fileTransfers.values.sortedByDescending(FileTransferState::startedAtMillis),
            recentFiles = core.recentFiles,
            phoneRinging = core.phoneRinging,
            notices = core.notices,
            pairedDevices = core.trustedDevices.map { device ->
                PairedDevice(
                    device.id, device.name, canRepair = device.id in core.repairable,
                    offRemotely = if (device.id == sessionDeviceId(core)) remoteOff(core) else emptySet(),
                )
            },
            sessionDeviceId = sessionDeviceId(core),
            sessionRemoteOff = remoteOff(core),
            fileTargets = core.fileTargets,
            textTargets = core.textTargets,
            webHandoffTargets = core.webHandoffTargets,
            screenSharing = core.screenSharing,
            phoneAlerts = phoneAlerts(core),
        )
    }

    private fun phoneAlerts(core: CoreSnapshot): PhoneAlertsControl? {
        if (core.directory.count { it.isTrusted && it.platform == DevicePlatform.MACOS } < 2) return null
        return PhoneAlertsControl(
            auto = core.attentionAuto,
            targetDeviceId = core.attentionDeviceId,
            chosenByUser = core.attentionManual,
            onCall = core.attentionOnCall,
            requests = if (core.attentionOnCall) emptyList() else core.attentionRequests.sorted(),
        )
    }

    /** "Alerts here" / "Alerts off" on each Mac's row, only while two or more Macs are paired. */
    private fun withPhoneAlerts(items: List<DeviceListItem>, core: CoreSnapshot): List<DeviceListItem> {
        val macs = core.directory.count { it.isTrusted && it.platform == DevicePlatform.MACOS }
        if (macs < 2) return items
        return items.map { item ->
            when {
                item.platform != DevicePlatform.MACOS -> item
                item.deviceId in core.alertsOff -> item.copy(alerts = PhoneAlerts.OFF)
                item.deviceId == core.attentionDeviceId -> item.copy(alerts = PhoneAlerts.HERE)
                else -> item
            }
        }
    }

    private fun sessionDeviceId(core: CoreSnapshot): String? = (core.pairingState as? PairingState.Connected)?.deviceId

    private fun remoteOff(core: CoreSnapshot): Set<TelunFeature> = core.remoteFeatures.filterValues { !it }.keys

    private fun device(item: DeviceListItem, core: CoreSnapshot, isRouted: Boolean): DeviceState {
        val allowed = core.telemetryAllowed[item.deviceId].orEmpty()
        val values = core.telemetry[item.deviceId]
        fun <T> metric(kind: TelemetryMetric, value: T?): Metric<T> = when {
            kind !in allowed -> Metric.Off
            value != null -> Metric.Value(value)
            else -> Metric.Waiting
        }
        val id = item.deviceId
        val ringing = id in core.remoteRinging
        val commands = if (item.mode == ConnectionMode.DISCONNECTED) emptySet() else buildSet { // PROD-57: nothing over a muted link
            if (id in core.clipboardOffered) add(DeviceCommand.CLIPBOARD)
            if (id in core.filesShown) add(DeviceCommand.SEND_FILE)
            if (id in core.pingTargets || item.bluetoothOnly && id in core.pingShown) add(DeviceCommand.PING)
            if (ringing) add(DeviceCommand.STOP_RING) else if (id in core.findTargets) add(DeviceCommand.RING)
            if (item.isConnected) add(DeviceCommand.BLUETOOTH_ONLY)
        }.filterNot { it in core.hiddenQuickActions && it != DeviceCommand.STOP_RING }.toSet()
        val legacy = item.isConnected && (isRouted || item.bluetoothOnly)
        return DeviceState(
            item = item,
            canRepair = item.deviceId in core.repairable,
            isRouted = isRouted,
            bluetoothNote = when {
                item.mode == ConnectionMode.BLUETOOTH_ONLY -> BLUETOOTH_ONLY_MODE_NOTE
                item.bluetoothOnly -> bluetoothOnlyNote(item.name, capabilitiesKnown = item.deviceId in core.linkCapabilitiesKnown)
                else -> null
            },
            // As before on Android: a received battery level is shown whenever it is there (the
            // coordinator prunes it when its grant goes away).
            battery = values?.battery?.let { Metric.Value(it) } ?: metric(TelemetryMetric.BATTERY, null),
            storage = metric(TelemetryMetric.STORAGE, values?.storage),
            memory = metric(TelemetryMetric.MEMORY, values?.memory),
            cpu = metric(TelemetryMetric.CPU, values?.cpu),
            temperature = metric(TelemetryMetric.TEMPERATURE, values?.temperature),
            carriesLegacyFeatures = legacy,
            commands = commands,
            quickActionsTurnedOff = legacy && commands.isEmpty(),
            takesWebLinks = id in core.webLinksShown,
        )
    }
}

/**
 * The AppState of a PairingCoordinator. Recomputed on any change of the core's UI-facing flows, the
 * settings or the discovery (the directory itself is read on its revision, as the UI did before);
 * emits only a changed state.
 */
internal class AppStateStore(
    private val pairing: PairingCoordinator,
    private val discovery: NsdDiscoveryService,
    settings: TelunSettings,
) {
    private val triggers: List<Flow<Any?>> = listOf(
        pairing.state, pairing.identityLost, pairing.blockedDeviceIds, pairing.peerIdentityLostDeviceIds,
        pairing.forgottenThereDeviceIds, pairing.forgotThisPhoneDeviceIds, pairing.stillPairedThere, pairing.devicesToPairAgain,
        pairing.bluetoothLinkedDeviceIds, pairing.trustedDeviceIds, pairing.telemetry,
        pairing.deviceDirectoryRevision, pairing.remoteFeatures, pairing.remoteRinging, pairing.fileTransfers, pairing.recentFiles,
        pairing.phoneRinging, pairing.clipboardStatus, pairing.pingStatus, pairing.wifiRequired, pairing.trustedDevices,
        pairing.screenCapture.isActive, settings.state, discovery.peers, pairing.connectionModesRevision,
    )

    fun current(): AppState = AppStateProjector.project(pairing.appStateSnapshot(discovery.peers.value))

    val states: Flow<AppState> = merge(*triggers.toTypedArray()).conflate().map { current() }.distinctUntilChanged()
}

/** What the UI may ask of the core (docs/ui-state-model.md "Actions"). Step 2: the card's commands. */
internal interface AppActions {
    /** [DeviceCommand.SEND_FILE] goes through the file picker: see [networkReady] and [sendFile]. */
    fun perform(command: DeviceCommand, deviceId: String)

    /**
     * True when [deviceId] has a session, so a feature that needs the network may go ahead (files,
     * screen share); with only its BLE link up the Wi-Fi notice shows instead.
     */
    fun networkReady(deviceId: String?): Boolean

    fun sendFile(deviceId: String, uri: android.net.Uri)

    fun disconnect(deviceId: String)

    fun forget(deviceId: String)

    /** Telemetry is sampled only for the device the visible screen shows (null: none). */
    fun screenShows(deviceId: String?)

    fun dismissWifiRequired()


    fun dismissFailure()

    /** "Scan pairing code" (null) or "Re-pair" a pinned Mac. */
    fun scanPairingCode(repair: String? = null)

    fun dismissPairAgain()

    fun stopLocalRinging()

    fun cancelTransfer(id: String)

    fun retryTransfer(id: String)

    fun clearTransferHistory()

    /** Recently Received: off the list only (null: all); the files stay. */
    fun removeRecentFiles(uris: Set<String>?)

    /** Stops Find on one Mac, or on every Mac (null) when Find is turned off. */
    fun stopFinding(deviceId: String?)

    /** Phone alerts: automatic switching on or off (Settings > Devices > [Mac]). */
    fun setAttentionAuto(enabled: Boolean)

    /** Phone alerts: send them to [deviceId]; false when the core refused (asleep, gone, on a call). */
    fun chooseAttentionMac(deviceId: String): Boolean

    /** The user's answer to a Mac's request to turn automatic switching off. */
    fun answerAttentionRequest(deviceId: String, allow: Boolean)

    fun pair(peer: DiscoveredPeer)

    fun resetIdentity()

    /** The share sheet's text to [deviceId] (clipboard). */
    fun sendText(deviceId: String, text: String)

    /** PROD-57: Connect (Automatic on both devices), any mode, and which quick-action tiles the cards show. */
    fun connect(deviceId: String)
    fun setConnectionMode(deviceId: String, mode: ConnectionMode)
    fun setQuickActionShown(command: DeviceCommand, shown: Boolean)

    fun closeQr()
}

/** [AppActions] over today's PairingCoordinator, 1:1 (the card's former callbacks). */
internal class PairingActions(private val pairing: PairingCoordinator) : AppActions {
    override fun perform(command: DeviceCommand, deviceId: String) {
        when (command) {
            DeviceCommand.CLIPBOARD -> pairing.sendClipboard(deviceId)
            DeviceCommand.SEND_FILE -> Unit // the UI opens the picker after networkReady
            DeviceCommand.PING -> pairing.sendPing(deviceId)
            DeviceCommand.RING -> pairing.startFinding(deviceId)
            DeviceCommand.STOP_RING -> pairing.stopFinding(deviceId)
            // PROD-57: the toggle tile flips Bluetooth only ↔ Automatic for this Mac.
            DeviceCommand.BLUETOOTH_ONLY -> pairing.setConnectionMode(
                deviceId,
                if (pairing.connectionModes.mode(deviceId) == ConnectionMode.BLUETOOTH_ONLY) ConnectionMode.AUTOMATIC else ConnectionMode.BLUETOOTH_ONLY,
            )
        }
    }

    /** PROD-57: Connect / Disconnect and the full mode picker of one Mac. */
    override fun connect(deviceId: String) = pairing.connect(deviceId)
    override fun setConnectionMode(deviceId: String, mode: ConnectionMode) = pairing.setConnectionMode(deviceId, mode)
    override fun setQuickActionShown(command: DeviceCommand, shown: Boolean) = pairing.settingsSetQuickActionShown(command.name, shown)

    override fun networkReady(deviceId: String?): Boolean = pairing.requireNetwork(deviceId)

    override fun sendFile(deviceId: String, uri: android.net.Uri) = pairing.sendFile(deviceId, uri)

    override fun disconnect(deviceId: String) = pairing.disconnect(deviceId)

    override fun forget(deviceId: String) = pairing.forget(deviceId)

    override fun screenShows(deviceId: String?) = pairing.showTelemetry(deviceId)

    override fun dismissWifiRequired() = pairing.dismissWifiRequired()


    override fun dismissFailure() = pairing.dismissFailure()

    override fun scanPairingCode(repair: String?) {
        if (repair == null) pairing.startQrScan() else pairing.startQrScan(repair)
    }

    override fun dismissPairAgain() = pairing.dismissDevicesToPairAgain()

    override fun stopLocalRinging() {
        pairing.stopLocalRinging()
    }

    override fun cancelTransfer(id: String) = pairing.cancelFileTransfer(id)

    override fun retryTransfer(id: String) = pairing.retryFileTransfer(id)

    override fun clearTransferHistory() = pairing.clearTransferHistory()

    override fun removeRecentFiles(uris: Set<String>?) = pairing.removeRecentFiles(uris)

    override fun stopFinding(deviceId: String?) {
        if (deviceId == null) pairing.stopFinding() else pairing.stopFinding(deviceId)
    }

    override fun setAttentionAuto(enabled: Boolean) = pairing.setAttentionAutoSwitching(enabled)

    override fun chooseAttentionMac(deviceId: String): Boolean = pairing.chooseAttentionMac(deviceId)

    override fun answerAttentionRequest(deviceId: String, allow: Boolean) = pairing.resolveAttentionSettingRequest(deviceId, allow)

    override fun pair(peer: DiscoveredPeer) {
        peer.host?.let { pairing.pair(it, peer.port ?: 42_458, peer.deviceNameHint, peer.deviceIdHint) }
    }

    override fun resetIdentity() = pairing.resetIdentity()

    override fun sendText(deviceId: String, text: String) {
        pairing.sendText(deviceId, text)
    }

    override fun closeQr() {
        pairing.closeQr()
    }
}


/**
 * The "Nearby" list: devices found on the network that are not paired. One listener owns one address and port, so adverts
 * that point at the same address and port are one device: the leftovers of earlier runs (a Mac that got a new id after a
 * reset keeps its old mDNS registration until it expires) and an advert of a paired device are not new devices. Of several
 * unpaired adverts for one endpoint, the most recently resolved one is shown.
 */
internal fun nearbyWithoutGhosts(discovered: List<dev.telun.core.discovery.DiscoveredPeer>, shownIds: Set<String>): List<dev.telun.core.discovery.DiscoveredPeer> {
    fun endpoint(peer: dev.telun.core.discovery.DiscoveredPeer) = if (peer.host != null && peer.port != null) peer.host to peer.port else null
    val pairedEndpoints = discovered.filter { it.deviceIdHint in shownIds }.mapNotNull(::endpoint).toSet()
    val unpaired = discovered.filter { it.deviceIdHint !in shownIds && endpoint(it) !in pairedEndpoints }
    val (located, unlocated) = unpaired.partition { endpoint(it) != null }
    val oneEach = located.groupBy { endpoint(it) }.values.map { group -> group.maxBy { it.seenAtMillis } }
    return discovered.filter { it in oneEach || it in unlocated }
}

/** PROD-57: the card's note while the user chose Bluetooth only for this Mac. */
internal const val BLUETOOTH_ONLY_MODE_NOTE = "Bluetooth only. Notifications, calls, clipboard, battery and Ring work; files and media need Wi‑Fi."

