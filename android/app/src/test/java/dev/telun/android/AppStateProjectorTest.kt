package dev.telun.android

import dev.telun.core.discovery.DiscoveredPeer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Phase 2 state model (docs/ui-state-model.md): the projector shows exactly what the core says. */
class AppStateProjectorTest {
    private val mac = "20000000-0000-4000-8000-00000000000b"
    private val air = "30000000-0000-4000-8000-00000000000c"

    private fun entry(id: String, name: String, connected: Boolean = true, routed: Boolean = false) =
        DeviceDirectoryEntry(
            id, name, true, if (connected) PeerConnectionState.CONNECTED else PeerConnectionState.OFFLINE,
            if (connected) mapOf("battery" to true) else null, DevicePlatform.MACOS, DeviceKind.COMPUTER, routed,
        )

    private fun peer(name: String, id: String?) = DiscoveredPeer(name, id, name, "macos", 1, "${name.lowercase()}.local", 42_458)

    @Test
    fun nothingKnownIsAnEmptyIdleState() {
        val state = AppStateProjector.project(CoreSnapshot())
        assertEquals(emptyList<DeviceState>(), state.devices)
        assertEquals(PairingFlow.Idle, state.pairingFlow)
        assertFalse(state.identityLost)
    }

    @Test
    fun aTcpSessionIsConnectedAndRoutedWithoutABluetoothNote() {
        val state = AppStateProjector.project(
            CoreSnapshot(
                directory = listOf(entry(mac, "Mac", routed = true)),
                pairingState = PairingState.Connected(mac, "Mac"),
            ),
        )
        assertEquals(listOf(mac), state.connectedDevices.map { it.id })
        assertEquals(mac, state.routedDeviceId)
        assertEquals("a connected session is a device, not a pairing flow", PairingFlow.Idle, state.pairingFlow)
        assertNull(state.devices[0].bluetoothNote)
    }

    @Test
    fun aBluetoothOnlyMacStaysConnectedWithItsNote() {
        val core = CoreSnapshot(directory = listOf(entry(mac, "Mac", connected = false)), bluetoothLinked = setOf(mac))
        val unknown = AppStateProjector.project(core).devices.single()
        assertTrue(unknown.item.isConnected)
        assertTrue(unknown.item.bluetoothOnly)
        assertEquals(bluetoothOnlyNote("Mac", capabilitiesKnown = false), unknown.bluetoothNote)
        val known = AppStateProjector.project(core.copy(linkCapabilitiesKnown = setOf(mac))).devices.single()
        assertEquals(bluetoothOnlyNote("Mac", capabilitiesKnown = true), known.bluetoothNote)
    }

    @Test
    fun devicesThatNeedAttentionAreNeverConnected() {
        val state = AppStateProjector.project(
            CoreSnapshot(
                directory = listOf(entry(mac, "Mac", connected = false), entry(air, "Air", connected = false)),
                forgottenThere = setOf(mac),
                blocked = setOf(air),
                repairable = setOf(mac),
            ),
        )
        assertEquals(emptyList<DeviceState>(), state.connectedDevices)
        assertEquals(setOf(mac, air), state.attentionDevices.map { it.id }.toSet())
        assertEquals(true, state.device(mac)?.canRepair)
        assertEquals(false, state.device(air)?.canRepair)
    }

    @Test
    fun offlineDevicesKeepTheirNameForTheUi() {
        val state = AppStateProjector.project(CoreSnapshot(directory = listOf(entry(mac, "Mac", connected = false))))
        assertEquals(emptyList<DeviceState>(), state.devices)
        assertEquals("Mac", state.knownDeviceNames[mac])
    }

    @Test
    fun telemetryIsOffWaitingOrAValue() {
        val battery = RemoteBatteryStatus(80, isCharging = false)
        val device = AppStateProjector.project(
            CoreSnapshot(
                directory = listOf(entry(mac, "Mac")),
                telemetry = mapOf(mac to DeviceTelemetry(battery = battery)),
                telemetryAllowed = mapOf(mac to setOf(TelemetryMetric.STORAGE)),
            ),
        ).devices.single()
        assertEquals("a received battery level shows as before", Metric.Value(battery), device.battery)
        assertEquals(Metric.Waiting, device.storage)
        assertEquals(Metric.Off, device.memory)
        assertTrue(device.cpu.isOff)
        assertNull(device.storage.current)
    }

    @Test
    fun pairingFlowAndAttentionLists() {
        val state = AppStateProjector.project(
            CoreSnapshot(
                pairingState = PairingState.Connecting("Mac"),
                identityLost = true,
                devicesToPairAgain = listOf("Mac"),
                stillPairedThere = mapOf(air to "Air"),
            ),
        )
        assertEquals(PairingFlow.Connecting("Mac"), state.pairingFlow)
        assertTrue(state.identityLost)
        assertEquals(listOf("Mac"), state.devicesToPairAgain)
        assertEquals(listOf(StillPairedDevice(air, "Air")), state.stillPairedThere)
    }

    @Test
    fun nearbyHidesDevicesAlreadyListed() {
        val state = AppStateProjector.project(
            CoreSnapshot(
                directory = listOf(entry(mac, "Mac")),
                discovered = listOf(peer("Mac", mac), peer("Other", null), peer("Air", air)),
            ),
        )
        assertEquals(listOf("Other", "Air"), state.nearby.map { it.deviceNameHint })
    }

    // Step 2: the card's commands

    @Test
    fun theRoutedMacShowsItsOfferedCommands() {
        val device = AppStateProjector.project(
            CoreSnapshot(
                directory = listOf(entry(mac, "Mac", routed = true)),
                clipboardOffered = setOf(mac), filesShown = setOf(mac), pingTargets = setOf(mac), findTargets = setOf(mac),
            ),
        ).devices.single()
        assertTrue(device.carriesLegacyFeatures)
        assertEquals(setOf(DeviceCommand.CLIPBOARD, DeviceCommand.SEND_FILE, DeviceCommand.PING, DeviceCommand.RING), device.commands)
        assertFalse(device.quickActionsTurnedOff)
    }

    @Test
    fun ringingShowsStopInsteadOfRingEvenWithoutAFindTarget() {
        val device = AppStateProjector.project(
            CoreSnapshot(directory = listOf(entry(mac, "Mac")), remoteRinging = setOf(mac)),
        ).devices.single()
        assertEquals(setOf(DeviceCommand.STOP_RING), device.commands)
    }

    @Test
    fun pingFromTheLastSessionOnlyForABluetoothOnlyMac() {
        val connected = AppStateProjector.project(
            CoreSnapshot(directory = listOf(entry(mac, "Mac")), pingShown = setOf(mac)),
        ).devices.single()
        assertEquals(emptySet<DeviceCommand>(), connected.commands)
        val linked = AppStateProjector.project(
            CoreSnapshot(directory = listOf(entry(mac, "Mac", connected = false)), bluetoothLinked = setOf(mac), pingShown = setOf(mac)),
        ).devices.single()
        assertEquals(setOf(DeviceCommand.PING), linked.commands)
        assertTrue(linked.carriesLegacyFeatures)
    }

    @Test
    fun theTurnedOffHintIsForTheLegacyCardOnly() {
        val state = AppStateProjector.project(
            CoreSnapshot(directory = listOf(entry(mac, "Mac", routed = true), entry(air, "Air"))),
        )
        assertTrue(state.device(mac)!!.quickActionsTurnedOff)
        assertFalse(state.device(air)!!.quickActionsTurnedOff)
    }

    // Step 3: transfers, ringing, notices, web links

    @Test
    fun transfersAreNewestFirstAndActiveIsDerived() {
        val old = FileTransferState("a", "a.txt", "Sent", active = false, progressPercent = null, startedAtMillis = 1)
        val new = FileTransferState("b", "b.txt", "Sending", active = true, progressPercent = 10, startedAtMillis = 2)
        val state = AppStateProjector.project(CoreSnapshot(fileTransfers = mapOf("a" to old, "b" to new)))
        assertEquals(listOf("b", "a"), state.transfers.map { it.id })
        assertTrue(state.transferActive)
        assertFalse(AppStateProjector.project(CoreSnapshot(fileTransfers = mapOf("a" to old))).transferActive)
    }

    @Test
    fun ringingNoticesAndWebLinksPassThrough() {
        val notices = Notices(clipboard = "Delivered", ping = null, wifiRequired = wifiRequiredNotice("Mac"))
        val state = AppStateProjector.project(
            CoreSnapshot(
                directory = listOf(entry(mac, "Mac"), entry(air, "Air")),
                webLinksShown = setOf(mac),
                phoneRinging = true,
                notices = notices,
            ),
        )
        assertTrue(state.phoneRinging)
        assertEquals(notices, state.notices)
        assertTrue(state.device(mac)!!.takesWebLinks)
        assertFalse(state.device(air)!!.takesWebLinks)
    }

    // Step 4: Settings, share sheet, screen sharing

    @Test
    fun pairedDevicesCarryRepairAndTheSessionsRemoteGrants() {
        val state = AppStateProjector.project(
            CoreSnapshot(
                trustedDevices = listOf(TrustedDevice(mac, "Mac"), TrustedDevice(air, "Air")),
                repairable = setOf(mac),
                pairingState = PairingState.Connected(mac, "Mac"),
                remoteFeatures = mapOf(TelunFeature.CLIPBOARD to false, TelunFeature.BATTERY to true),
            ),
        )
        assertEquals(listOf(mac, air), state.pairedDevices.map { it.id })
        assertTrue(state.pairedDevices[0].canRepair)
        assertEquals(setOf(TelunFeature.CLIPBOARD), state.pairedDevices[0].offRemotely)
        assertEquals("remote grants belong to the connected session only", emptySet<TelunFeature>(), state.pairedDevices[1].offRemotely)
        assertEquals(mac, state.sessionDeviceId)
        assertEquals(setOf(TelunFeature.CLIPBOARD), state.sessionRemoteOff)
    }

    @Test
    fun shareTargetsAndScreenSharingPassThrough() {
        val files = listOf(ShareTarget(mac, "Mac"))
        val state = AppStateProjector.project(
            CoreSnapshot(fileTargets = files, textTargets = emptyList(), webHandoffTargets = setOf(mac), screenSharing = true),
        )
        assertEquals(files, state.fileTargets)
        assertEquals(emptyList<ShareTarget>(), state.textTargets)
        assertEquals(setOf(mac), state.webHandoffTargets)
        assertTrue(state.screenSharing)
        assertNull("no session", state.sessionDeviceId)
    }

    @Test
    fun phoneAlertsControlNeedsTwoMacsAndHidesRequestsDuringACall() {
        val one = CoreSnapshot(directory = listOf(entry(mac, "Mac")), attentionDeviceId = mac)
        assertNull("one Mac: nothing to steer", AppStateProjector.project(one).phoneAlerts)

        val two = CoreSnapshot(
            directory = listOf(entry(mac, "Mac"), entry(air, "Air")),
            attentionDeviceId = mac, attentionAuto = false, attentionManual = true,
            attentionRequests = setOf(air),
        )
        val control = AppStateProjector.project(two).phoneAlerts!!
        assertEquals(mac, control.targetDeviceId)
        assertFalse(control.auto)
        assertTrue(control.chosenByUser)
        assertEquals(listOf(air), control.requests)

        val onCall = AppStateProjector.project(two.copy(attentionOnCall = true)).phoneAlerts!!
        assertTrue(onCall.onCall)
        assertEquals("no prompt in the middle of a call", emptyList<String>(), onCall.requests)
    }
}
