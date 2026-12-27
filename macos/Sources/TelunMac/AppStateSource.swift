import Foundation

// APP STATE MODEL: the core's read port (docs/ui-state-model.md). Only getters PairingCoordinator
// already offers the panel; nothing here changes or decides anything.
extension PairingCoordinator {
    func appStateSnapshot(discovered: [DiscoveredPeer]) -> CoreSnapshot {
        let directory = deviceDirectory
        let ids = directory.map(\.deviceID)
        var core = CoreSnapshot()
        core.directory = directory
        core.keptWithoutSession = devicesKeptWithoutSession
        core.connectionModes = connectionModes.states.mapValues(\.mode)
        core.modesByPeer = modesSetByPeer
        core.turnedOff = turnedOffDeviceIDs
        core.hiddenQuickActions = Set(DeviceCommand.allCases.filter { settings.hiddenQuickActions.contains("\($0)") })
        core.bleLinked = bleLinkedDeviceIDs
        core.blocked = blockedDeviceIDs
        core.forgottenThere = forgottenThereDeviceIDs
        core.forgotThisMac = forgotThisMacDeviceIDs
        core.identityLostThere = peerIdentityLostDeviceIDs
        core.identityRecovery = identityRecovery
        core.pairingState = state
        core.trustWarnings = trustWarnings
        core.devicesToPairAgain = devicesToPairAgain
        core.stillPairedThere = stillPairedThere
        core.trustedDeviceIDs = trustedDeviceIDs
        core.repairable = Set(ids.filter(canRepair))
        core.linkCapabilitiesKnown = Set(ids.filter(linkCapabilitiesKnown))
        core.telemetry = telemetry
        core.telemetryAllowed = Dictionary(ids.map { id in
            (id, Set(TelemetryMetric.allCases.filter { isTelemetryAvailable($0, for: id) }))
        }, uniquingKeysWith: { first, _ in first })
        core.bleTransportRunning = bleTransportRunning
        core.phoneAlerts = Dictionary(ids.compactMap { id in phoneAlerts(for: id).map { (id, $0) } }, uniquingKeysWith: { first, _ in first })
        if bleTransportRunning {
            core.transport = Dictionary(ids.map { ($0, connectionStatus(for: $0)) }, uniquingKeysWith: { first, _ in first })
        }
        core.fileTransferActive = fileTransferActive
        core.mediaUnreachable = mediaUnreachable
        core.discovered = discovered
        let cardFeatures: [FeatureApplicability.Feature] = [.clipboard, .files, .findDevice, .ping, .linkToPhone]
        core.targets = Dictionary(uniqueKeysWithValues: cardFeatures.map { feature in
            (feature, Set(targets(for: feature).map(\.deviceID)))
        })
        core.shownOnCard = Dictionary(ids.map { id in (id, Set(cardFeatures.filter { shownOnCard($0, id) })) },
                                      uniquingKeysWith: { first, _ in first })
        core.ringing = Set(ids.filter(find.isRinging))
        core.webcamEnabled = webcamLabsEnabled
        core.phoneAppsEnabled = phoneAppsLabsEnabled
        core.screenShareEnabled = screenShareEnabled
        core.webcamActive = webcam.flatMap { $0.isActive ? [$0.deviceID] : nil }.map(Set.init) ?? []
        core.callsAvailable = isFeatureAvailable(.calls)
        core.notificationsAvailable = isFeatureAvailable(.notifications)
        core.notificationsAuthorized = notificationsAuthorized
        core.notificationPermissionDetermined = notificationPermissionDetermined
        core.fileTransferCount = fileTransfers.count
        core.activeTransfer = fileTransfers.values.filter(\.active).max { $0.startedAt < $1.startedAt }.map {
            TransferSummary(id: $0.id, name: $0.name, peerName: $0.peerName, outgoing: $0.outgoing,
                            percent: TransferSummary.percent(in: $0.status))
        }
        core.finishedSends = Dictionary(uniqueKeysWithValues: fileTransfers.values.filter { $0.outgoing && !$0.active }.map {
            ($0.id, FinishedSend(name: $0.name, saved: $0.status == FileTransferText.saved($0.name, on: $0.peerName)))
        })
        core.clipboardArrival = clipboardArrival
        core.notificationArrival = notificationArrival
        core.notificationStack = notificationStack
        core.recentFiles = recentFiles
        core.finishedCall = finishedRemoteCall
        core.remoteCall = remoteCall
        core.macRinging = macRinging
        core.notices = CardNotices(clipboard: clipboardStatus, ping: pingStatus, call: callStatus, files: fileSendFailure)
        core.trustedDevices = trustedDevices
        let pairedIDs = trustedDevices.map(\.id)
        core.repairable.formUnion(pairedIDs.filter(canRepair))
        core.macPins = Set(pairedIDs.filter(isMacPin))
        core.remoteFeatures = remoteFeatures
        core.notificationHistory = notificationHistory
        return core
    }
}

/// The feature objects the UI binds to directly (their own settings and cards). They belong to the
/// features, not to the core's state, so the views get them without the PairingCoordinator.
@MainActor
struct FeatureSurfaces {
    let quickActions: QuickActions
    let mediaRemote: MediaRemoteController
    let mediaController: MediaController
    let shortcuts: ShortcutSettings
    let notificationActions: NotificationActionSettings
    let callApps: CallAppSettings
}

extension PairingCoordinator {
    var featureSurfaces: FeatureSurfaces {
        FeatureSurfaces(quickActions: quickActions, mediaRemote: mediaRemote, mediaController: mediaController,
                        shortcuts: shortcuts, notificationActions: notificationActions, callApps: callApps)
    }
}
