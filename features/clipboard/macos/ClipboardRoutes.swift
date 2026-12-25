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
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(incoming.text, forType: .string)
        if let html = incoming.html { pasteboard.setData(Data(html.utf8), forType: .html) }
        clipboardAutoSendGate.noteOwnWrite(changeCount: pasteboard.changeCount) // not the user copying: it must not bounce back
        diagnostics.record(category: "clipboard", event: incoming.html == nil ? "text_received" : "rich_received")
        NSLog("PLUGIN clipboard received")
        noteClipboardArrival(from: inbound.sender)
        session.send(acknowledgement)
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
