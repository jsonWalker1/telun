package dev.telun.android

import dev.telun.core.discovery.DiscoveredPeer

// APP STATE MODEL: the core's read port (docs/ui-state-model.md). Only getters PairingCoordinator
// already offers the UI; nothing here changes or decides anything.
internal fun PairingCoordinator.appStateSnapshot(discovered: List<DiscoveredPeer>): CoreSnapshot {
    val directory = deviceDirectory()
    val ids = directory.map { it.deviceId }
    val trusted = trustedDevices.value.map { it.id }
    return CoreSnapshot(
        directory = directory,
        attentionDeviceId = attentionDeviceId(),
        attentionAuto = attentionAutoSwitching(),
        attentionManual = attentionChosenManually(),
        attentionOnCall = attentionOnCall(),
        attentionRequests = pendingAttentionSettingRequests(),
        alertsOff = ids.filterNot(::phoneAlertsAllowed).toSet(),
        bluetoothLinked = bluetoothLinkedDeviceIds.value,
        connectionModes = connectionModes.all().mapValues { it.value.mode },
        modesByPeer = modesByPeer(),
        hiddenQuickActions = settingsState().hiddenQuickActions.mapNotNull { name -> DeviceCommand.entries.firstOrNull { it.name == name } }.toSet(),
        blocked = blockedDeviceIds.value,
        forgottenThere = forgottenThereDeviceIds.value,
        forgotThisPhone = forgotThisPhoneDeviceIds.value,
        identityLostThere = peerIdentityLostDeviceIds.value,
        identityLost = identityLost.value,
        pairingState = state.value,
        devicesToPairAgain = devicesToPairAgain.value,
        stillPairedThere = stillPairedThere.value,
        trustedDeviceIds = trustedDeviceIds.value,
        repairable = (ids + trusted).filter(::canRepair).toSet(),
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
        recentFiles = recentFiles.value,
        phoneRinging = phoneRinging.value,
        notices = Notices(clipboard = clipboardStatus.value, ping = pingStatus.value, wifiRequired = wifiRequired.value),
        trustedDevices = trustedDevices.value,
        remoteFeatures = remoteFeatures.value,
        fileTargets = targets(FeatureApplicability.Feature.FILES).map { ShareTarget(it.deviceId, it.name) },
        textTargets = targets(FeatureApplicability.Feature.CLIPBOARD).map { ShareTarget(it.deviceId, it.name) },
        webHandoffTargets = ids.filter {
            applicability(FeatureApplicability.Feature.WEB_HANDOFF, it, localIsSource = true) == FeatureApplicabilityResult.OFFERED
        }.toSet(),
        screenSharing = screenCapture.isActive.value,
        discovered = discovered,
    )
}

/** The feature objects the UI binds to directly (their own cards), handed over without the coordinator. */
internal class FeatureSurfaces(val quickActions: QuickActions)

internal val PairingCoordinator.featureSurfaces: FeatureSurfaces get() = FeatureSurfaces(quickActions)
