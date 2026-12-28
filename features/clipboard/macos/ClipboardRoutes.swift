import AppKit
import Foundation

/// MD-5: a clipboard arrives from any connected peer it is offered with (direction and its own grant, checked here). The
/// sender is the session the message came on, never the routed peer. An unauthenticated session gets no
/// `clipboard.rejected` reply, because the router drops its messages before they reach this code.
extension PairingCoordinator {
    func registerClipboardRoutes(on router: FeatureRouter<Session>) {
        // Signals, not payloads: a retransmission has to be answered again, so the message id is checked here.
        router.register("clipboard.update", "clipboard.rich", delivery: .signal) { [weak self] in try self?.clipboardArrived($0) }
        router.register("clipboard.ack", delivery: .signal) { [weak self] in self?.clipboardAnswered($0, delivered: true) }
        router.register("clipboard.rejected", delivery: .signal) { [weak self] in self?.clipboardAnswered($0, delivered: false) }
    }

    private func clipboardArrived(_ inbound: FeatureRouter<Session>.Inbound) throws {
        guard let messageID = inbound.message.messageId else { throw PairingError.invalidMessage }
        let session = inbound.session
        let accepted = device(inbound.sender).map { ClipboardReceiveAction.acceptsSender($0.profile, receiver: localProfile) } ?? false
        guard accepted, featureEnabled(.clipboard, current: session) else {
            session.send(PairingMessage(kind: "clipboard.rejected", sessionId: session.id, messageId: messageID))
            sendFeatureState()
            return
        }
        let acknowledgement = PairingMessage(kind: "clipboard.ack", sessionId: session.id, messageId: messageID)
        // The sender retried before our ack arrived: acknowledge again, apply once, and do not count it as an error.
        guard ClipboardReceiveAction.forMessage(isNewMessageID: session.acceptMessageID(messageID)) == .apply else {
            session.send(acknowledgement)
            return
        }
        guard let body = openPlainPayload(inbound.message),
              let incoming = IncomingClipboard(kind: inbound.message.kind, body: body) else { throw PairingError.invalidMessage }
        applyIncomingClipboard(incoming, from: inbound.sender, route: nil)
        NSLog("PLUGIN clipboard received")
        session.send(acknowledgement)
    }

    /// Both routes (TCP and the BLE link) write a received clipboard here. [route]: the diagnostics outcome ("ble"), nil
    /// over TCP. A sensitive one is concealed, kept on this Mac and cleared after a minute; its content is never logged.
    func applyIncomingClipboard(_ incoming: IncomingClipboard, from deviceID: String, route: String?) {
        let changeCount = ClipboardPasteboard.write(incoming)
        clipboardAutoSendGate.noteOwnWrite(changeCount: changeCount) // not the user copying: it must not bounce back
        let event = incoming.sensitive != nil ? "sensitive_received" : incoming.html == nil ? "text_received" : "rich_received"
        diagnostics.record(category: "clipboard", event: event, outcome: route ?? "ok")
        if incoming.sensitive != nil {
            sensitiveClipboardExpiry.schedule(changeCount: changeCount) { [weak self] cleared in
                guard let self else { return }
                if cleared {
                    clipboardAutoSendGate.noteOwnWrite(changeCount: NSPasteboard.general.changeCount)
                    diagnostics.record(category: "clipboard", event: "sensitive_cleared")
                }
                sensitiveClipboardEnded()
            }
        }
        noteClipboardArrival(from: deviceID, sensitive: incoming.sensitive, changeCount: changeCount)
    }

    private func clipboardAnswered(_ inbound: FeatureRouter<Session>.Inbound, delivered: Bool) {
        guard let messageID = inbound.message.messageId else { return }
        let sender = inbound.sender
        let status = delivered ? "Delivered to \(displayName(sender))" : "Clipboard is turned off on \(displayName(sender))"
        finishClipboardSend(ClipboardSends.Key(deviceID: sender, messageID: messageID), success: delivered, status: status) {
            delivered ? $0.acknowledge(messageID: messageID, from: sender) : $0.reject(messageID: messageID, from: sender)
        }
        if delivered { NSLog("PLUGIN clipboard acknowledged") }
    }
}
