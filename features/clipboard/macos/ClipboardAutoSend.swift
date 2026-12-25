import AppKit
import Foundation

/// What the Mac does when the user copies (like Apple's Universal Clipboard: the last copy wins, nothing to press).
/// A change of the pasteboard is sent to the phone unless it came from Telun itself (a clipboard that just arrived
/// from the phone must not bounce back), the setting is off, it is a password (concealed), or there is no text that
/// fits. Pure: the coordinator reads the pasteboard and sends. The count the app started with is not "a copy".
struct ClipboardAutoSendGate {
    /// Apple's own Universal Clipboard marks what it delivered from another device (verified 2026-12-25 on two Macs):
    /// that is not the user copying here, so it is not sent on (and does not make this Mac the attention Mac).
    static let remoteClipboardType = NSPasteboard.PasteboardType("com.apple.is-remote-clipboard")

    static func isRemote(_ types: [NSPasteboard.PasteboardType]) -> Bool { types.contains(remoteClipboardType) }

    private var seen: Int
    private var ownWrite: Int?

    init(changeCount: Int) {
        seen = changeCount
    }

    /// Telun wrote the pasteboard itself (a clipboard from the phone): that change is not the user copying.
    mutating func noteOwnWrite(changeCount: Int) {
        ownWrite = changeCount
    }

    /// True when the pasteboard changed to something that goes to the phone. The closures are read only when the count moved.
    mutating func shouldSend(changeCount: Int, enabled: Bool, refuseConcealed: Bool,
                             remote: () -> Bool = { false }, concealed: () -> Bool, text: () -> String?) -> Bool {
        guard changeCount != seen else { return false }
        seen = changeCount
        guard ownWrite != changeCount, enabled, !remote() else { return false }
        if refuseConcealed, concealed() { return false }
        guard let text = text(), !text.isEmpty, clipboardTextFits(text) else { return false }
        return true
    }
}
