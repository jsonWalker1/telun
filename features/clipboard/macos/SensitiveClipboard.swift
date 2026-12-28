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
            // The marks before the text (security review 2026-12-28): a history tool that reads the text sees them too.
            pasteboard.setData(Data(), forType: concealedType)
            pasteboard.setData(Data(), forType: ClipboardAutoSendGate.transientType)
            pasteboard.setString(incoming.text, forType: .string)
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
/// Reviews 2026-12-28: the minute is wall-clock time (a Mac asleep within it clears it at the wake, not a minute of
/// uptime later); sleep and quit clear it at once ([clearPending]); a crash leaves the change count in [defaults], and
/// the next launch clears it ([clearLeftover]).
@MainActor
final class SensitiveClipboardExpiry {
    nonisolated static let lifetime: TimeInterval = 60
    static let leftoverKey = "clipboard.sensitive_pending_change_count"

    private let pasteboard: NSPasteboard
    private let lifetime: TimeInterval
    private let defaults: UserDefaults?
    private var pending: (changeCount: Int, work: DispatchWorkItem, onEnded: (Bool) -> Void)?

    init(pasteboard: NSPasteboard = .general, lifetime: TimeInterval = SensitiveClipboardExpiry.lifetime,
         defaults: UserDefaults? = .standard) {
        self.pasteboard = pasteboard
        self.lifetime = lifetime
        self.defaults = defaults
    }

    /// The sensitive clipboard written at [changeCount]. [onEnded] runs when its time is up or [clearPending] ran: true
    /// when Telun cleared it, false when the user had copied something else.
    func schedule(changeCount: Int, onEnded: @escaping (Bool) -> Void = { _ in }) {
        cancel()
        let work = DispatchWorkItem { [weak self] in self?.clearPending() }
        pending = (changeCount, work, onEnded)
        defaults?.set(changeCount, forKey: Self.leftoverKey)
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + lifetime, execute: work)
    }

    /// Ends the pending one now (its time is up, the Mac goes to sleep, Telun quits). True when it cleared.
    @discardableResult
    func clearPending() -> Bool {
        guard let current = pending else { return false }
        cancel()
        let cleared = clearIfUnchanged(current.changeCount)
        current.onEnded(cleared)
        return cleared
    }

    /// At launch: a sensitive clipboard a crashed Telun left is cleared, if the pasteboard still holds it (its change
    /// count and the concealed mark). True when it cleared.
    @discardableResult
    func clearLeftover() -> Bool {
        guard let changeCount = defaults?.object(forKey: Self.leftoverKey) as? Int else { return false }
        defaults?.removeObject(forKey: Self.leftoverKey)
        guard (pasteboard.types ?? []).contains(ClipboardPasteboard.concealedType) else { return false }
        return clearIfUnchanged(changeCount)
    }

    /// Clears now if the pasteboard still holds what was written at [changeCount]. True when it cleared.
    @discardableResult
    func clearIfUnchanged(_ changeCount: Int) -> Bool {
        guard pasteboard.changeCount == changeCount else { return false }
        pasteboard.clearContents()
        return true
    }

    func cancel() {
        pending?.work.cancel()
        pending = nil
        defaults?.removeObject(forKey: Self.leftoverKey)
    }
}
