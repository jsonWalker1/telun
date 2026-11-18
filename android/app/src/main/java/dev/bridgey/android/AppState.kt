package dev.bridgey.android

import dev.bridgey.core.discovery.DiscoveredPeer
import dev.bridgey.core.discovery.NsdDiscoveryService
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
// and nearby devices. Step 2: the card's commands. Notices, transfers, calls and QR follow later.

/** A command on one device's card. What it does is [AppActions]' job. */
internal enum class DeviceCommand { CLIPBOARD, SEND_FILE, PING, RING, STOP_RING }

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
) {
    val id: String get() = item.deviceId
}

internal sealed interface PairingFlow {
    data object Idle : PairingFlow
    data class Connecting(val peerName: String) : PairingFlow
    data class Verification(val peerName: String, val code: String) : PairingFlow
    data class Failed(val message: String) : PairingFlow
}

internal data class StillPairedDevice(val deviceId: String, val name: String)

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
    /** Names of every device in the directory, also offline ones (e.g. the preferred Mac). */
    val knownDeviceNames: Map<String, String> = emptyMap(),
) {
    val connectedDevices: List<DeviceState> get() = devices.filter { it.item.isConnected }
    val attentionDevices: List<DeviceState> get() = devices.filter { !it.item.isConnected && it.item.needsAttention }
    val routedDeviceId: String? get() = devices.firstOrNull { it.isRouted }?.id

    fun device(deviceId: String): DeviceState? = devices.firstOrNull { it.id == deviceId }
}

/** Everything the projector reads, as plain values taken from the core at one moment. */
internal data class CoreSnapshot(
    val directory: List<DeviceDirectoryEntry> = emptyList(),
    val bluetoothLinked: Set<String> = emptySet(),
    val blocked: Set<String> = emptySet(),
    val forgottenThere: Set<String> = emptySet(),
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
    val discovered: List<DiscoveredPeer> = emptyList(),
)

internal object AppStateProjector {
    fun project(core: CoreSnapshot): AppState {
        val items = DeviceList.items(
            core.directory,
            bluetoothLinked = core.bluetoothLinked,
            blocked = core.blocked,
            forgottenThere = core.forgottenThere,
            identityLostThere = core.identityLostThere,
        )
        val routed = core.directory.firstOrNull { it.isRouted }?.deviceId
        val shown = items.map { it.deviceId }.toSet()
        return AppState(
            identityLost = core.identityLost,
            pairingFlow = when (val state = core.pairingState) {
                is PairingState.Idle, is PairingState.Connected -> PairingFlow.Idle
                is PairingState.Connecting -> PairingFlow.Connecting(state.peerName)
                is PairingState.Verification -> PairingFlow.Verification(state.peerName, state.code)
                is PairingState.Failed -> PairingFlow.Failed(state.message)
            },
            devices = items.map { device(it, core, isRouted = it.deviceId == routed) },
            devicesToPairAgain = core.devicesToPairAgain,
            stillPairedThere = core.stillPairedThere.map { (id, name) -> StillPairedDevice(id, name) },
            nearby = core.discovered.filter { it.deviceIdHint !in shown },
            trustedDeviceIds = core.trustedDeviceIds,
            knownDeviceNames = core.directory.associate { it.deviceId to it.name },
        )
    }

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
        val commands = buildSet {
            if (id in core.clipboardOffered) add(DeviceCommand.CLIPBOARD)
            if (id in core.filesShown) add(DeviceCommand.SEND_FILE)
            if (id in core.pingTargets || item.bluetoothOnly && id in core.pingShown) add(DeviceCommand.PING)
            if (ringing) add(DeviceCommand.STOP_RING) else if (id in core.findTargets) add(DeviceCommand.RING)
        }
        val legacy = item.isConnected && (isRouted || item.bluetoothOnly)
        return DeviceState(
            item = item,
            canRepair = item.deviceId in core.repairable,
            isRouted = isRouted,
            bluetoothNote = if (item.bluetoothOnly) {
                bluetoothOnlyNote(item.name, capabilitiesKnown = item.deviceId in core.linkCapabilitiesKnown)
            } else {
                null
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
    settings: BridgeySettings,
) {
    private val triggers: List<Flow<Any?>> = listOf(
        pairing.state, pairing.identityLost, pairing.blockedDeviceIds, pairing.peerIdentityLostDeviceIds,
        pairing.forgottenThereDeviceIds, pairing.stillPairedThere, pairing.devicesToPairAgain,
        pairing.bluetoothLinkedDeviceIds, pairing.trustedDeviceIds, pairing.telemetry,
        pairing.deviceDirectoryRevision, pairing.remoteFeatures, pairing.remoteRinging, settings.state, discovery.peers,
    )

    fun current(): AppState = AppStateProjector.project(pairing.appStateSnapshot(discovery.peers.value))

    val states: Flow<AppState> = merge(*triggers.toTypedArray()).conflate().map { current() }.distinctUntilChanged()
}

/** What the UI may ask of the core (docs/ui-state-model.md "Actions"). Step 2: the card's commands. */
internal interface AppActions {
    /** [DeviceCommand.SEND_FILE] goes through the file picker: see [canSendFiles] and [sendFile]. */
    fun perform(command: DeviceCommand, deviceId: String)

    /** True when [deviceId] can take files now; with only its BLE link up the Wi-Fi notice shows instead. */
    fun canSendFiles(deviceId: String): Boolean

    fun sendFile(deviceId: String, uri: android.net.Uri)

    fun disconnect(deviceId: String)
}

/** [AppActions] over today's PairingCoordinator, 1:1 (the card's former callbacks). */
internal class PairingActions(private val pairing: PairingCoordinator) : AppActions {
    override fun perform(command: DeviceCommand, deviceId: String) {
        when (command) {
            DeviceCommand.CLIPBOARD -> pairing.sendClipboard(deviceId)
            DeviceCommand.SEND_FILE -> Unit // the UI opens the picker after canSendFiles
            DeviceCommand.PING -> pairing.sendPing(deviceId)
            DeviceCommand.RING -> pairing.startFinding(deviceId)
            DeviceCommand.STOP_RING -> pairing.stopFinding(deviceId)
        }
    }

    override fun canSendFiles(deviceId: String): Boolean = pairing.requireNetwork(deviceId)

    override fun sendFile(deviceId: String, uri: android.net.Uri) = pairing.sendFile(deviceId, uri)

    override fun disconnect(deviceId: String) = pairing.disconnect(deviceId)
}
