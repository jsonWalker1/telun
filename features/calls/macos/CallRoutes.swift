import Foundation

/// The phone's side of a call: the answer to a dial from the Phone window, the call's state, and the result of an action.
extension PairingCoordinator {
    func registerCallRoutes(on router: FeatureRouter<Session>) {
        // The answer to the Phone window's call, from the phone it called on, routed or not.
        router.register("calls.started", "calls.confirmation_required", "calls.rejected", delivery: .signal) { [weak self] inbound in
            self?.receiveCallAnswer(kind: inbound.message.kind, requestID: inbound.message.messageId, from: inbound.sender)
        }
        router.register("calls.state", gate: { [weak self] in self?.featureEnabled(.calls, current: $0) ?? false }) { [weak self] inbound in
            guard let self, case .connected = state,
                  let call = try? JSONDecoder().decode(CallStatePayload.self, from: inbound.payload), call.isUsable else {
                throw PairingError.invalidMessage
            }
            updateRemoteCallFromTelecom(call, deviceID: inbound.sender)
        }
        router.register("calls.action.ack") { [weak self] inbound in
            guard let self, case .connected = state,
                  let ack = try? JSONDecoder().decode(CallActionAckPayload.self, from: inbound.payload), ack.version == 1 else {
                throw PairingError.invalidMessage
            }
            // Only a failure for the call on screen is worth saying; an ack for a call that already ended is a normal race.
            if !ack.accepted, remoteCall?.notificationID == ack.callId {
                setTransientCallStatus("Android could not \(ack.action) the call")
            }
        }
    }
}

extension CallStatePayload {
    /// A version-1 state for a call with a UUID id, a state this Mac knows and a caller of a sane length.
    var isUsable: Bool {
        version == 1
            && UUID(uuidString: callId) != nil
            && isKnownRemoteCallState(state)
            && callerName.utf8.count <= 128
            && callerNumber.utf8.count <= 64
    }
}
