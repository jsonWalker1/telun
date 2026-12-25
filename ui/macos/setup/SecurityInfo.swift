import AppKit
import SwiftUI

// "How Telun keeps you safe" (UX 2026-12-25): what the product does, in plain words, and what it does not cover.
// Every sentence traces to something the code does; no "safe" or "secure" without the mechanism beside it. The phone has
// the same text (ui/android/setup/SecurityInfo.kt).

extension Notification.Name {
    static let telunShowSecurityInfo = Notification.Name("dev.telun.securityinfo.show")
}

struct SecuritySection: Equatable {
    let title: String
    let body: String
    var expandedByDefault = false
}

enum SecurityInfoCopy {
    static var link: String { "How \(ProductName.display) keeps you safe" }
    static var welcomeLine: String { "\(ProductName.display) talks directly between your devices, with no server." }
    static let bluetoothLine = "Bluetooth is off until you turn it on. Only devices you have already paired can connect."

    static var summary: String {
        "\(ProductName.display) connects your phone and Mac directly. Nothing goes through a \(ProductName.display) server. "
            + "Your devices prove who they are with a private key that never leaves them, and everything they send is encrypted. "
            + "Below is how that works, and what it does not cover."
    }

    static var sections: [SecuritySection] {
        let app = ProductName.display
        return [
            SecuritySection(
                title: "Your private key",
                body: "Each device makes a private key that works like its signature. On a Mac the key is created inside the Secure Enclave, a protected chip, when the Mac has one; "
                    + "that key cannot be copied out and is useless on any other Mac. Keys made earlier, and Macs without the chip, keep the key in software in the Keychain. "
                    + "On Android the key is kept in the Android Keystore, in secure hardware when the phone has it, and Android keys are never backed up."),
            SecuritySection(
                title: "Pairing and the check code",
                body: "To pair, your Mac shows a QR code. It holds a one-time secret that exists only in memory. It works for 120 seconds, and sleep or a locked screen cancels it. "
                    + "Pairing needs that code: the phone has to scan it. Your phone and Mac then each show a 6-digit check code. If the codes match, select Accept on the Mac. "
                    + "\(app) then saves each device's key, and from then on it accepts only that device."),
            SecuritySection(
                title: "On your network",
                body: "Devices talk over TLS 1.3, a standard way to encrypt a connection. The certificates are throw-away ones with no outside authority behind them. "
                    + "Who you are talking to is decided by the saved keys from pairing. A device that is not paired is disconnected without a reply."),
            SecuritySection(
                title: "Bluetooth",
                body: "Bluetooth is a second way to reach a device you have already paired. The two devices agree a fresh secret key, check each other's signatures, then encrypt every message. "
                    + "Replayed or out-of-order messages close the link. A device that is not paired never gets past the first message. "
                    + "Bluetooth is off until you turn it on. It is still one more way for a device in radio range to try to reach \(app)."),
            SecuritySection(
                title: "Good to know",
                body: "Not yet independently reviewed. The new pairing design still needs a review by an outside cryptography expert. That has not happened yet.\n\n"
                    + "Still visible on your network. Encryption does not hide that \(app) traffic exists, which devices are talking, or roughly how much. "
                    + "And it cannot protect anything on a device that is already compromised.",
                expandedByDefault: true),
        ]
    }

    /// What this Mac's key protection is, as the app reports it (never assumed).
    static func keyStatus(_ protection: IdentityProtection?) -> String {
        switch protection {
        case nil: return "This Mac: no key yet."
        case .secureEnclave?: return "This Mac: your key is in the Secure Enclave."
        case .software?: return "This Mac: your key is stored in the Keychain, as a software key. It is encrypted and protected by macOS, but it is not locked to this Mac's chip."
        }
    }

    static let keyNote = "A hardware key is stronger; a software key works the same way."
}

struct SecurityInfoView: View {
    let protection: IdentityProtection?
    @State private var open: Set<String>

    init(protection: IdentityProtection?) {
        self.protection = protection
        _open = State(initialValue: Set(SecurityInfoCopy.sections.filter(\.expandedByDefault).map(\.title)))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(SecurityInfoCopy.link).font(.largeTitle.weight(.semibold))
                Text(SecurityInfoCopy.summary).font(.title3).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Your devices").font(.headline).foregroundStyle(.secondary)
                    Text(SecurityInfoCopy.keyStatus(protection)).font(.body)
                    Text(SecurityInfoCopy.keyNote).font(.callout).foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
                ForEach(SecurityInfoCopy.sections, id: \.title) { section in
                    Divider()
                    DisclosureGroup(isExpanded: Binding(
                        get: { open.contains(section.title) },
                        set: { if $0 { open.insert(section.title) } else { open.remove(section.title) } })
                    ) {
                        Text(section.body).font(.body).lineSpacing(3).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
                    } label: {
                        Text(section.title).font(.title3.weight(.medium))
                    }
                }
            }
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 600, height: 640)
    }
}

final class SecurityInfoWindowController: NSWindowController {
    private let pairing: PairingCoordinator

    init(pairing: PairingCoordinator) {
        self.pairing = pairing
        let window = NSWindow(contentViewController: NSHostingController(rootView: SecurityInfoView(protection: pairing.identityProtection)))
        window.title = SecurityInfoCopy.link
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Rebuilt on each opening so the key status is read live.
    func show() {
        window?.contentViewController = NSHostingController(rootView: SecurityInfoView(protection: pairing.identityProtection))
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}
