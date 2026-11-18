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
        core.bleLinked = bleLinkedDeviceIDs
        core.blocked = blockedDeviceIDs
        core.forgottenThere = forgottenThereDeviceIDs
        core.identityLostThere = peerIdentityLostDeviceIDs
        core.identityRecovery = identityRecovery
        core.pairingState = state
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
        core.callsAvailable = isFeatureAvailable(.calls)
        core.notificationsAvailable = isFeatureAvailable(.notifications)
        core.notificationsAuthorized = notificationsAuthorized
        core.notificationPermissionDetermined = notificationPermissionDetermined
        core.fileTransferCount = fileTransfers.count
        core.remoteCall = remoteCall
        core.macRinging = macRinging
        core.notices = CardNotices(clipboard: clipboardStatus, ping: pingStatus, call: callStatus)
        return core
    }
}
