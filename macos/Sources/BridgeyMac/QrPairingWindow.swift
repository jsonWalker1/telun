import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

// QR PAIRING V1 PHASE 2 - the Mac QR window (docs/QR_PAIRING_V1.md §10.3, §10.4): a separate window, not
// the menu-bar panel (which closes on focus loss). It only shows `PairingCoordinator.qrPhase` and calls
// the coordinator's local actions; closing it is Cancel. Copy is the normative text of §10.3.

final class QrPairingWindowController: NSWindowController, NSWindowDelegate {
    private let pairing: PairingCoordinator

    init(pairing: PairingCoordinator) {
        self.pairing = pairing
        let window = NSWindow(contentViewController: NSHostingController(rootView: QrPairingView(pairing: pairing)))
        Ink.darkWindow(window)
        window.styleMask = [.titled, .closable]
        window.setContentSize(NSSize(width: 420, height: 560))
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(title: String) {
        window?.title = title
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { pairing.closeQrPairing() }
}

/// The text of every phase (§10.3), kept apart from the view so it can be tested.
struct QrPairingCopy: Equatable {
    var title: String
    var detail: String?
    var showsCode = false
    var primary: String?
    var secondary: String?

    /// `compareCode` (review 7, R7-1): an earlier locked attempt in this window ended without pairing,
    /// so a phone may still show an old "Click Accept" screen; this prompt asks to compare the code.
    static func make(_ phase: QrPairingResponder.Phase, target: String?, compareCode: Bool = false) -> QrPairingCopy {
        if compareCode, case let .confirm(prompt) = phase {
            var copy = make(phase, target: target)
            copy.detail = "An earlier attempt in this window stopped, so check carefully: accept only if your phone shows check code \(shownCode(prompt.checkCode)). "
                + (copy.detail ?? "")
            return copy
        }
        switch phase {
        case .idle, .showing:
            return QrPairingCopy(title: target.map { "Scan this code with \($0)" } ?? "Scan this code with your phone",
                                 detail: "1. Open \(ProductName.display) on your Android phone. 2. Tap \(target == nil ? "Scan pairing code" : "Re-pair next to this Mac"). 3. Point the camera at this code.",
                                 primary: "New Code", secondary: "Cancel")
        case .connecting:
            return QrPairingCopy(title: "Connecting to a phone…", detail: "Keep \(ProductName.display) open on your phone.", secondary: "Cancel")
        case let .confirm(prompt):
            switch prompt.kind {
            case .newPairing:
                return QrPairingCopy(title: "Pair with “\(prompt.name)”?",
                                     detail: "Accept only if your phone is now asking you to click Accept.",
                                     showsCode: true, primary: "Accept", secondary: "Decline")
            case .refreshExisting:
                return QrPairingCopy(title: "Pair with “\(prompt.name)”?",
                                     detail: "\(prompt.name) is already paired with this Mac. Accepting reconnects it; nothing is replaced. Accept only if \(prompt.name) is now asking you to click Accept.",
                                     showsCode: true, primary: "Accept", secondary: "Decline")
            case .refreshRepair:
                return QrPairingCopy(title: "Re-pair “\(prompt.name)”?",
                                     detail: "\(prompt.name) is still set up with this Mac. Accepting reconnects it; nothing is replaced and its settings stay. Accept only if \(prompt.name) is now asking you to click Accept.",
                                     showsCode: true, primary: "Accept", secondary: "Decline")
            case .replace:
                return QrPairingCopy(title: "Re-pair “\(prompt.name)”?",
                                     detail: "\(prompt.name) was paired with this Mac before. Accept only if you started over on \(prompt.name) and it's now asking you to click Accept. The earlier pairing is replaced, and settings for \(prompt.name) on this Mac start fresh.",
                                     showsCode: true, primary: "Accept", secondary: "Decline")
            }
        case .finishing:
            return QrPairingCopy(title: "Finishing…", detail: "If the phone asks you to confirm, confirm there.", secondary: "Cancel")
        case let .paired(name):
            return QrPairingCopy(title: "\(name) is paired", primary: "Done")
        case let .ended(outcome):
            switch outcome {
            case .expired:
                return QrPairingCopy(title: "This code has expired", primary: "New Code", secondary: "Close")
            case .sleep:
                return QrPairingCopy(title: "Code cancelled", detail: "This Mac went to sleep, so the code stopped working.", primary: "New Code", secondary: "Close")
            case .screenLocked:
                return QrPairingCopy(title: "Code cancelled", detail: "The screen was locked, so the code stopped working.", primary: "New Code", secondary: "Close")
            case .tooManyAttempts:
                return QrPairingCopy(title: "The code was used incorrectly too many times", detail: "Nothing was saved.", primary: "New Code", secondary: "Close")
            case .identityChanged:
                return QrPairingCopy(title: "Code cancelled", detail: "This Mac's security key changed. Nothing was saved.", secondary: "Close")
            case .targetForgotten:
                return QrPairingCopy(title: "Code cancelled", detail: "The device was forgotten on this Mac. Nothing was saved.", secondary: "Close")
            case .cancelled:
                return QrPairingCopy(title: "Pairing cancelled", detail: "Nothing was saved.", primary: "New Code", secondary: "Close")
            case .declined:
                return QrPairingCopy(title: "Pairing declined", detail: "Nothing was saved.", primary: "New Code", secondary: "Close")
            case .failed:
                return QrPairingCopy(title: "Pairing stopped", detail: "The phone cancelled or the connection was lost. Nothing was saved.", primary: "New Code", secondary: "Close")
            case .timedOut:
                return QrPairingCopy(title: "Pairing stopped", detail: "It took too long. Nothing was saved.", primary: "New Code", secondary: "Close")
            case let .alreadyPaired(name, repairable):
                return QrPairingCopy(title: "“\(name)” is already paired with this Mac",
                                     detail: repairable
                                        ? "Nothing was changed. If you started over on \(name), close this window and click Re-pair \(name)… next to it."
                                        : "Nothing was changed. If you started over on \(name), forget it in Settings, then pair it as a new phone.",
                                     secondary: "Close")
            case let .otherPhone(targetName):
                return QrPairingCopy(title: "This code was only for \(targetName)", detail: "Another phone scanned it. Nothing was saved.",
                                     primary: "New Code", secondary: "Close")
            case .saveFailed:
                return QrPairingCopy(title: "Couldn't save the pairing", detail: "Nothing was changed on this Mac. Try again.", primary: "New Code", secondary: "Close")
            }
        }
    }

    /// The banner while the QR window is not in front (§10.3): never the check code or anything from the
    /// QR (N10; banners can appear on a locked screen). Nil = no banner for this phase.
    static func notification(_ phase: QrPairingResponder.Phase, target: String?) -> (title: String, body: String)? {
        switch phase {
        case .confirm:
            return (make(phase, target: target).title, "Open \(ProductName.display) to accept or decline.")
        case let .paired(name):
            return ("\(name) is paired", "\(ProductName.display) is connected.")
        default:
            return nil
        }
    }

    /// "4 8 2, 9 1 3" for VoiceOver (§10.6).
    static func spokenCode(_ code: UInt32) -> String {
        let digits = Array(String(format: "%06u", code)).map(String.init)
        return "Check code " + digits[0..<3].joined(separator: " ") + ", " + digits[3..<6].joined(separator: " ")
    }

    static func shownCode(_ code: UInt32) -> String {
        let text = String(format: "%06u", code)
        return "\(text.prefix(3)) \(text.suffix(3))"
    }
}

private struct QrPairingView: View {
    @ObservedObject var pairing: PairingCoordinator

    var body: some View {
        let copy = QrPairingCopy.make(pairing.qrPhase, target: pairing.qrRepairTargetName, compareCode: pairing.qrCompareCode)
        VStack(spacing: 18) {
            if case let .showing(uri, expiresAt) = pairing.qrPhase {
                QrCodeImage(text: uri)
                    .frame(width: 260, height: 260)
                    .accessibilityLabel("Pairing code. Scan it with \(ProductName.display) on your phone.")
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let remaining = max(0, Int(expiresAt - QrPairingResponder.continuousNow()))
                    Text("Code expires in \(remaining / 60):\(String(format: "%02d", remaining % 60))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            } else if case .connecting = pairing.qrPhase {
                ProgressView()
            } else if case .finishing = pairing.qrPhase {
                ProgressView()
            }
            Text(copy.title).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            if let detail = copy.detail {
                Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Variant B (review 7): the phone's own screen is the check; the code stays as a small label
            // for anyone who wants to compare it.
            if case let .confirm(prompt) = pairing.qrPhase {
                // R7-1: after a stopped attempt the code is the check again, shown large.
                Text("Check code \(QrPairingCopy.shownCode(prompt.checkCode))")
                    .font(pairing.qrCompareCode ? .system(size: 32, weight: .semibold, design: .monospaced) : .caption.monospacedDigit())
                    .foregroundStyle(pairing.qrCompareCode ? .primary : .secondary)
                    .accessibilityLabel(QrPairingCopy.spokenCode(prompt.checkCode))
            }
            Spacer(minLength: 0)
            HStack {
                if let secondary = copy.secondary {
                    // Esc = Cancel / Decline; Accept is never the default button (§10.4).
                    Button(secondary) { secondaryAction(secondary) }.keyboardShortcut(.cancelAction)
                }
                Spacer()
                if let primary = copy.primary {
                    if primary == "Done" {
                        Button(primary) { primaryAction(primary) }.keyboardShortcut(.defaultAction)
                    } else {
                        Button(primary) { primaryAction(primary) }
                    }
                }
            }
        }
        .padding(24)
        .frame(width: 420, height: 560)
        .onChange(of: pairing.qrPhase) { _, phase in announce(phase) }
    }

    private func primaryAction(_ title: String) {
        switch title {
        case "Accept": pairing.acceptQrPairing()
        case "New Code": pairing.restartQrPairing()
        default: pairing.closeQrPairingWindow()
        }
    }

    private func secondaryAction(_ title: String) {
        if title == "Decline" { pairing.declineQrPairing() } else { pairing.closeQrPairingWindow() }
    }

    private func announce(_ phase: QrPairingResponder.Phase) {
        var text = QrPairingCopy.make(phase, target: pairing.qrRepairTargetName).title
        if case let .confirm(prompt) = phase { text += ". " + QrPairingCopy.spokenCode(prompt.checkCode) }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

/// The QR image: correction level M, nearest-neighbour scaling, a quiet zone of 4 modules, black on white
/// in both appearances (§10.4). No copy, drag, save or share.
private struct QrCodeImage: View {
    let text: String

    var body: some View {
        if let image = Self.render(text) {
            Image(nsImage: image).interpolation(.none).resizable().aspectRatio(1, contentMode: .fit)
        } else {
            Color.white
        }
    }

    static func render(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        // CIQRCodeGenerator adds one module of margin; add three more for the quiet zone of four.
        let modules = output.extent.width
        let padded = output.transformed(by: CGAffineTransform(translationX: 3, y: 3))
            .composited(over: CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: modules + 6, height: modules + 6)))
        let context = CIContext()
        guard let cgImage = context.createCGImage(padded, from: padded.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: modules + 6, height: modules + 6))
    }
}
