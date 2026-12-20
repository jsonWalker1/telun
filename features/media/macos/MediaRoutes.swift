import Foundation

/// The phone's player: its state, and the result of an action this Mac sent it. Both come from the phone whose player the
/// remote shows, so a message from any other peer never reaches the handler.
extension PairingCoordinator {
    func registerMediaRoutes(on router: FeatureRouter<Session>) {
        router.register("media.remote.state", gate: { [weak self] in self?.mediaRemoteSender($0) != nil }) { [weak self] inbound in
            guard let self, let sender = mediaRemoteSender(inbound.session),
                  let state = MediaRemoteStatePayload.parse(inbound.payload) else { throw PairingError.invalidMessage }
            sessionNoLongerSuspect(sender)   // something arrived over this TCP session: it reaches the phone
            if mediaRemote.receive(state, from: sender) {
                mediaFlowedOverTCP.insert(sender)
                mediaHeldOverBle = nil       // TCP media again: this phone is back, or another phone took over
            }
            recordFirstMediaState(sender: sender, in: inbound.session)
        }
        router.register("media.remote.action.ack", gate: { [weak self] session in
            guard let self, let sender = mediaRemoteSender(session) else { return false }
            return sender == mediaRemote.deviceID
        }) { [weak self] inbound in
            guard let ack = MediaRemoteActionAckPayload.parse(inbound.payload) else { throw PairingError.invalidMessage }
            self?.mediaRemote.receiveAck(ack)
        }
    }
}
