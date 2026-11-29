import AppKit

/// Passwords on the clipboard: password managers mark them `org.nspasteboard.ConcealedType`
/// (nspasteboard.org convention); such items are not sent.
enum ClipboardSensitivity {
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    static let refusal = "Passwords aren't sent."

    static func isConcealed(_ types: [NSPasteboard.PasteboardType]) -> Bool {
        types.contains(concealedType)
    }
}

/// Services ▸ "Send Text with Telun": the selected text goes to a phone without touching the
/// clipboard. One device: sent at once; several: the user chooses (never a guess).
@MainActor
final class TextSendServiceProvider: NSObject {
    private weak var pairing: PairingCoordinator?
    private let settings: BridgeySettings

    init(pairing: PairingCoordinator, settings: BridgeySettings) {
        self.pairing = pairing
        self.settings = settings
    }

    @objc func sendTextWithTelun(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            error.pointee = "There is no text to send." as NSString
            return
        }
        if settings.refuseSensitiveClipboard, ClipboardSensitivity.isConcealed(pasteboard.types ?? []) {
            error.pointee = ClipboardSensitivity.refusal as NSString
            return
        }
        MainRunLoop.perform { [weak self] in self?.send(text) } // TLN-0027: a modal confirmation follows
    }

    private func send(_ text: String) {
        guard let pairing else { return }
        let devices = pairing.targets(for: .clipboard)
        switch devices.count {
        case 0:
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "No device can receive text"
            alert.informativeText = "Open \(ProductName.display) on your phone and make sure Clipboard is on. Nothing was sent."
            alert.runModal()
        case 1:
            pairing.sendText(text, to: devices[0].deviceID)
        default:
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Send the text to:"
            let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 280, height: 26), pullsDown: false)
            picker.addItems(withTitles: devices.map(\.name))
            alert.accessoryView = picker
            alert.addButton(withTitle: "Send")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            pairing.sendText(text, to: devices[picker.indexOfSelectedItem].deviceID)
        }
    }
}
