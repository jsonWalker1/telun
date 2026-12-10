import Foundation

/// What the coordinator does around the QR pin write; all of it stays in the pairing coordinator.
struct QrTrustEffects {
    /// The offer is spent: `qrLockedSession = nil`.
    var pinWritten: () -> Void
    /// Pending dials expecting this device, then the device's connected session unless it is the QR one.
    var endOtherSessions: (String) -> Void
    var resetDeviceState: (String) -> Void
    var cancelReconnect: (String) -> Void
    /// `trustedDeviceIDs` refresh and `bleCentral?.peersChanged()`.
    var trustChanged: () -> Void
}

/// The trust step of PAIRED (§7.2), moved unchanged out of `completeQrPairing` (M2.3c) so that the real
/// order of its operations can be called from a test without a coordinator. No `Network` here.
enum QrCompletion {
    /// nil: the pin was not written and nothing else happened. Otherwise the stored deviceID and the write
    /// result. The pin is written (compare-and-set) first; the responder learns of it; only then do the
    /// effects run.
    static func commitPin(_ write: QrPinWrite, registry: DeviceRegistry, responder: QrPairingResponder,
                          effects: QrTrustEffects) -> (id: String, result: PinWriteResult)? {
        let result = registry.replacePin(deviceID: write.deviceID, expected: write.expected, identityKey: write.identityKey,
                                         name: write.name, verifiedPlatform: write.verifiedPlatform)
        guard responder.pinWritten(result) else { return nil }
        let id: String
        switch result {
        case let .created(deviceID), let .refreshed(deviceID), let .replaced(deviceID): id = deviceID
        case .failed: return nil
        }
        effects.pinWritten()
        effects.endOtherSessions(id)
        if case .replaced = result {
            effects.resetDeviceState(id)
        } else {
            effects.cancelReconnect(id)
        }
        effects.trustChanged()
        return (id, result)
    }
}

extension QrSessionRules {
    /// The first line of `receiveQr`: a message for a closing or no longer registered session is dropped.
    static func acceptsMessage(closing: Bool, registered: Bool) -> Bool { !closing && registered }
}
