import AppKit
import Foundation

/// Writes a received clipboard to the pasteboard. A sensitive one (a 2FA code or a password the phone's source app
/// marked private, `clipboard.rich` version 2) is written for this Mac only (no Universal Clipboard to an iPhone or
/// iPad) and marked concealed and transient (nspasteboard.org: clipboard history tools don't keep it).
enum ClipboardPasteboard {
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    /// Returns the pasteboard's change count after the write.
    @discardableResult
    static func write(_ incoming: IncomingClipboard, to pasteboard: NSPasteboard = .general) -> Int {
        if incoming.sensitive != nil {
            pasteboard.prepareForNewContents(with: .currentHostOnly)
            pasteboard.setString(incoming.text, forType: .string)
            pasteboard.setData(Data(), forType: concealedType)
            pasteboard.setData(Data(), forType: ClipboardAutoSendGate.transientType)
        } else {
            pasteboard.clearContents()
            pasteboard.setString(incoming.text, forType: .string)
            if let html = incoming.html { pasteboard.setData(Data(html.utf8), forType: .html) }
        }
        return pasteboard.changeCount
    }
}

/// Clears a sensitive clipboard from this Mac after [lifetime], unless the user copied something else meanwhile (the
/// pasteboard's change count moved on). One at a time: a newer sensitive clipboard replaces the pending clear.
@MainActor
final class SensitiveClipboardExpiry {
    nonisolated static let lifetime: TimeInterval = 60

    private let pasteboard: NSPasteboard
    private let lifetime: TimeInterval
    private var pending: DispatchWorkItem?

    init(pasteboard: NSPasteboard = .general, lifetime: TimeInterval = SensitiveClipboardExpiry.lifetime) {
        self.pasteboard = pasteboard
        self.lifetime = lifetime
    }

    /// The sensitive clipboard written at [changeCount]; [onCleared] runs only when Telun cleared it.
    func schedule(changeCount: Int, onCleared: @escaping () -> Void = {}) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            pending = nil
            if clearIfUnchanged(changeCount) { onCleared() }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + lifetime, execute: work)
    }

    /// Clears now if the pasteboard still holds what was written at [changeCount]. True when it cleared.
    @discardableResult
    func clearIfUnchanged(_ changeCount: Int) -> Bool {
        guard pasteboard.changeCount == changeCount else { return false }
        pasteboard.clearContents()
        return true
    }

    func cancel() {
        pending?.cancel()
        pending = nil
    }
}
