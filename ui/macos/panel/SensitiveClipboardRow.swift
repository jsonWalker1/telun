import AppKit
import SwiftUI

/// A received 2FA code or password while it is on the clipboard (ux 2026-12-28): what it is, never the text, the time until
/// Telun clears it, and Clear now. Gone once it is cleared or the user copied something else.
/// In the notch overview and in the menu bar panel (also with the notch off, code review 2026-12-28).
struct SensitiveClipboardRow: View {
    let arrival: ClipboardArrival
    let actions: AppActions

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            if let left = arrival.sensitiveRemaining(now: context.date, pasteboardChangeCount: NSPasteboard.general.changeCount) {
                let what = arrival.sensitive == .code ? "Code" : "Password"
                let seconds = Int(left.rounded(.up))
                HStack(spacing: 10) {
                    Image(systemName: "key.fill").foregroundStyle(Ink.muted)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(what) from \(arrival.deviceName)").font(.callout)
                        Text("Ready to paste · clears in \(seconds / 60):\(String(format: "%02d", seconds % 60))")
                            .font(.caption).foregroundStyle(Ink.muted).monospacedDigit()
                    }
                    Spacer(minLength: 8)
                    Button("Clear now") { actions.clearSensitiveClipboard() }
                        .buttonStyle(InkChipButtonStyle())
                        .controlSize(.small)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(what) from \(arrival.deviceName) on the clipboard. Clears in \(seconds) seconds.")
                .accessibilityAction(named: "Clear now") { actions.clearSensitiveClipboard() }
            }
        }
    }
}
