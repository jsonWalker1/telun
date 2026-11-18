package dev.bridgey.android

import dev.bridgey.core.discovery.DiscoveredPeer

// APP STATE MODEL: the core's read port (docs/ui-state-model.md). Only getters PairingCoordinator
// already offers the UI; nothing here changes or decides anything.
internal fun PairingCoordinator.appStateSnapshot(discovered: List<DiscoveredPeer>): CoreSnapshot {
    val directory = deviceDirectory()
    val ids = directory.map { it.deviceId }
    return CoreSnapshot(
        directory = directory,
        bluetoothLinked = bluetoothLinkedDeviceIds.value,
        blocked = blockedDeviceIds.value,
        forgottenThere = forgottenThereDeviceIds.value,
        identityLostThere = peerIdentityLostDeviceIds.value,
        identityLost = identityLost.value,
        pairingState = state.value,
        devicesToPairAgain = devicesToPairAgain.value,
        stillPairedThere = stillPairedThere.value,
        trustedDeviceIds = trustedDeviceIds.value,
        repairable = ids.filter(::canRepair).toSet(),
        linkCapabilitiesKnown = ids.filter(::linkCapabilitiesKnown).toSet(),
        telemetry = telemetry.value,
        telemetryAllowed = ids.associateWith { id -> TelemetryMetric.entries.filter { isTelemetryAvailable(it, id) }.toSet() },
        clipboardOffered = ids.filter { offeredTo(FeatureApplicability.Feature.CLIPBOARD, it) }.toSet(),
        filesShown = ids.filter { shownOnCard(FeatureApplicability.Feature.FILES, it) }.toSet(),
        pingTargets = targets(FeatureApplicability.Feature.PING).map { it.deviceId }.toSet(),
        findTargets = targets(FeatureApplicability.Feature.FIND_DEVICE).map { it.deviceId }.toSet(),
        pingShown = ids.filter { shownOnCard(FeatureApplicability.Feature.PING, it) }.toSet(),
        remoteRinging = remoteRinging.value,
        webLinksShown = ids.filter { shownOnCard(FeatureApplicability.Feature.WEB_HANDOFF, it) }.toSet(),
        fileTransfers = fileTransfers.value,
        phoneRinging = phoneRinging.value,
        notices = Notices(clipboard = clipboardStatus.value, ping = pingStatus.value, wifiRequired = wifiRequired.value),
        discovered = discovered,
    )
}
