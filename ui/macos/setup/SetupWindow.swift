import AppKit
import SwiftUI

extension Notification.Name {
    /// Opens (or brings forward) the setup guide window: from the panel's "Continue setup" and Settings > Setup guide.
    static let telunShowSetup = Notification.Name("dev.telun.setup.show")
}

/// The first-run setup guide in its own window (UX 2026-12-25): it opens by itself on the first launch, one step per
/// screen, large type, a normal wizard footer (the skip link on the left, the main button on the right).
final class SetupWindowController: NSWindowController, NSWindowDelegate {
    private final class Holder { weak var window: NSWindow? }

    init(appState: AppStateStore, settings: TelunSettings, actions: AppActions) {
        let holder = Holder()
        let view = SetupWizardView(appState: appState, settings: settings, actions: actions) { holder.window?.close() }
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "\(ProductName.display) Setup"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.setContentSize(NSSize(width: 580, height: 720))
        window.isReleasedWhenClosed = false
        window.center()
        holder.window = window
        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SetupWizardView: View {
    @ObservedObject var appState: AppStateStore
    @ObservedObject var settings: TelunSettings
    let actions: AppActions
    let onFinish: () -> Void
    /// Re-reads the live status each second: Accessibility has no callback, and the phone answers on its own time.
    @State private var tick = 0
    @State private var qrShown = false

    private var state: AppState { appState.state }

    private var status: MacSetupStatus {
        let phones = state.pairedDevices.filter { !$0.isMacPin }
        let waiting: String? = phones.first(where: { phone in
            if case .waiting? = settings.phoneAppsRequests[phone.id] { return true } else { return false }
        })?.name
        return MacSetupStatus(
            notifications: state.notificationsAuthorized,
            bluetooth: settings.bleTransportEnabled,
            paired: !phones.isEmpty,
            accessibility: AXIsProcessTrusted(),
            phoneApps: settings.phoneAppsEnabled,
            pairedPhoneCount: phones.count,
            onlyPhoneName: phones.count == 1 ? phones.first?.name : nil,
            waitingOnPhone: waiting,
            qrShown: qrShown,
            secondMac: settings.setupSecondMac)
    }

    private var step: MacSetupStep { MacSetupStep(rawValue: settings.setupStep) ?? .welcome }

    private func symbol(_ step: MacSetupStep) -> String {
        switch step {
        case .welcome: return "link.circle.fill"
        case .notifications: return "bell.badge.fill"
        case .bluetooth: return "dot.radiowaves.left.and.right"
        case .pair: return "qrcode"
        case .phone: return "iphone.gen3"
        case .notch: return "rectangle.topthird.inset.filled"
        case .accessibility: return "hand.point.up.left.fill"
        case .done: return "checkmark.circle.fill"
        }
    }

    private func advance(_ s: MacSetupStatus) { settings.setSetupStep(MacSetupSteps.next(after: step, s)) }

    /// The answer on the welcome screen only chooses which steps follow; it never blocks.
    private func answerWelcome(secondMac: Bool, _ s: MacSetupStatus) {
        settings.setSetupSecondMac(secondMac)
        var answered = s
        answered.secondMac = secondMac
        settings.setSetupStep(MacSetupSteps.next(after: .welcome, answered))
    }

    private func primary(_ s: MacSetupStatus) {
        switch step {
        case .welcome: answerWelcome(secondMac: false, s)
        case .done:
            settings.completeOnboarding()
            onFinish()
        case .notifications: actions.enableNotifications()
        case .bluetooth: actions.setBleTransportEnabled(true)
        case .pair:
            qrShown = true
            actions.showQrPairing(repair: nil)
        case .accessibility:
            // The system prompt appears only once per app; this also lists Telun in the pane, and the pane is opened
            // directly so the button always does something.
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        case .notch:
            settings.setNotchIslandEnabled(true)
            advance(s)
        case .phone:
            if s.secondMac {
                if let phone = state.pairedDevices.first(where: { !$0.isMacPin }) { actions.requestPhoneApps(phone.id) }
            } else {
                advance(s)
            }
        }
    }

    var body: some View {
        let s = status
        _ = tick
        let copy = MacSetupSteps.copy(step, s)
        return VStack(spacing: 0) {
            progress
            Spacer(minLength: 16)
            SetupIllustration(step: step)
                .padding(.bottom, 14)
            Text(copy.title)
                .font(.largeTitle.weight(.semibold))
                .multilineTextAlignment(.center)
                .padding(.bottom, 14)
            Text(copy.body)
                .font(.title3)
                .lineSpacing(4)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 480, alignment: .leading)
            if !copy.instructions.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(copy.instructions.enumerated()), id: \.offset) { index, text in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(index + 1)").font(.headline).foregroundStyle(.tint).frame(width: 20, alignment: .trailing)
                            Text(text).font(.body).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: 480, alignment: .leading)
                .padding(.top, 14)
            }
            if let note = copy.note {
                Text(note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 480, alignment: .leading)
                    .padding(.top, 12)
            }
            if step == .accessibility, !s.accessibility {
                Button("Show \(ProductName.display) in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                }
                .buttonStyle(.link)
                .padding(.top, 10)
            }
            if step == .welcome {
                VStack(spacing: 4) {
                    Text(SecurityInfoCopy.welcomeLine).font(.body).foregroundStyle(.secondary)
                    Button(SecurityInfoCopy.link) { NotificationCenter.default.post(name: .telunShowSecurityInfo, object: nil) }
                        .buttonStyle(.link)
                }
                .padding(.top, 14)
            }
            if step == .pair, settings.setupSecondMac {
                Toggle("Use Bluetooth for a faster link on this Mac", isOn: Binding(
                    get: { settings.bleTransportEnabled }, set: { actions.setBleTransportEnabled($0) }))
                    .toggleStyle(.switch)
                    .frame(maxWidth: 480, alignment: .leading).padding(.top, 12)
                Text(SecurityInfoCopy.bluetoothLine).font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: 480, alignment: .leading)
            }
            if step == .bluetooth {
                Text(SecurityInfoCopy.bluetoothLine).font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: 480, alignment: .leading).padding(.top, 10)
            }
            if let line = copy.status {
                Label(line, systemImage: "circle.dotted")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .padding(.top, 16)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            Spacer(minLength: 16)
            footer(copy, s)
        }
        .padding(.horizontal, 40)
        .padding(.vertical, 28)
        .frame(width: 580, height: 720)
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            tick += 1
            // Back from System Settings, the QR window or the phone's answer: carry on once the thing is in place.
            let live = status
            if step != .welcome, step != .done, step != .notch, MacSetupSteps.isSatisfied(step, live) { advance(live) }
        }
    }

    private var progress: some View {
        HStack(spacing: 8) {
            let middle = MacSetupStep.allCases.filter { $0 != .welcome && $0 != .done }
            ForEach(middle, id: \.self) { item in
                Circle()
                    .fill(item == step ? Color.accentColor : Color.secondary.opacity(0.3))
                    .frame(width: 8, height: 8)
            }
        }
        .opacity(MacSetupSteps.position(step) == nil ? 0 : 1)
        .accessibilityLabel(MacSetupSteps.position(step).map { "Step \($0.0) of \($0.1)" } ?? "")
    }

    private func footer(_ copy: MacSetupCopy, _ s: MacSetupStatus) -> some View {
        HStack {
            if let secondary = copy.secondary {
                Button(secondary) {
                    if step == .welcome { answerWelcome(secondMac: true, s); return }
                    if step == .notch { settings.setNotchIslandEnabled(false) }
                    advance(s)
                }
                .buttonStyle(.link)
                .font(.body)
            }
            Spacer()
            Button(copy.primary) { primary(s) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
    }
}
