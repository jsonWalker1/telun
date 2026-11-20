import AppKit
import SwiftUI

@MainActor
final class CallOverlayWindowController: NSWindowController {
    init(pairing: PairingCoordinator) {
        let root = CallOverlayView(pairing: pairing)
        let panel = NSPanel(contentViewController: NSHostingController(rootView: root))
        Ink.darkWindow(panel)
        panel.styleMask = [.nonactivatingPanel, .fullSizeContentView]
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.animationBehavior = .utilityWindow
        panel.setContentSize(NSSize(width: callOverlayWidth, height: callOverlayFullHeight))
        super.init(window: panel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// CALLS MVP A: `compact` = the one-line card (call in progress, or ended/missed).
    func show(compact: Bool = false) {
        window?.setContentSize(NSSize(width: callOverlayWidth, height: compact ? callOverlayCompactHeight : callOverlayFullHeight))
        positionNearTopRight()
        window?.orderFrontRegardless()
    }

    func hide() {
        window?.orderOut(nil)
    }

    private func positionNearTopRight() {
        guard let window, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let frame = window.frame
        let visible = screen.visibleFrame
        window.setFrameOrigin(NSPoint(
            x: visible.maxX - frame.width - 18,
            y: visible.maxY - frame.height - 18
        ))
    }
}

private let callOverlayWidth: CGFloat = 390
private let callOverlayFullHeight: CGFloat = 154
private let callOverlayCompactHeight: CGFloat = 64

private struct CallOverlayView: View {
    @ObservedObject var pairing: PairingCoordinator

    private var isCompact: Bool {
        callOverlayIsCompact(callType: pairing.remoteCall?.type, hasFinishedCall: pairing.finishedRemoteCall != nil,
                             expanded: pairing.callOverlayExpanded)
    }

    var body: some View {
        Group {
            if let call = pairing.remoteCall, isCompact {
                compactCall(call)
            } else if let call = pairing.remoteCall {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        Image(nsImage: NSApp.applicationIconImage)
                            .resizable()
                            .frame(width: 42, height: 42)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(remoteCallStatusTitle(call.type))
                                .font(.headline)
                            Text(call.caller.isEmpty ? call.applicationName : call.caller)
                                .font(.title3.weight(.semibold))
                                .lineLimit(1)
                        }
                        Spacer()
                        if call.type == "ongoing" {
                            Button {
                                pairing.toggleCallOverlayExpanded()
                            } label: {
                                Image(systemName: "chevron.up.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Collapse call controls")
                        }
                        if !call.packageName.isEmpty {
                            Menu {
                                Button("Don't show calls from \(call.applicationName) on this Mac") {
                                    pairing.hideCalls(fromPackage: call.packageName)
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(.secondary)
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .help("Call options")
                        }
                        Button {
                            pairing.hideCallOverlay()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Hide call controls; they remain available in \(ProductName.display)")
                    }

                    if call.actions.isEmpty {
                        Text("Use the phone to control this call.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 10) {
                            ForEach(orderedCallActions(call.actions).prefix(2)) { action in
                                // CALL-1: locked after one action until the phone's next call state.
                                // BRIDGEY CALL CONTINUITY: only the Answer action ever gets a route
                                // picker, and only when Android actually reported routes for this
                                // call (never shown for Decline/Hang Up, never invented when empty).
                                if action.title.localizedCaseInsensitiveContains("answer"), !call.availableAudioRoutes.isEmpty {
                                    // Answer itself is always a plain button (the phone's current route);
                                    // the route choice is a separate small menu next to it.
                                    HStack(spacing: 4) {
                                        Button(action.title) {
                                            pairing.performRemoteCallAction(action)
                                        }
                                        .buttonStyle(CallActionButtonStyle(color: callActionColor(action.title)))
                                        .frame(maxWidth: .infinity)
                                        Menu {
                                            ForEach(call.availableAudioRoutes, id: \.self) { route in
                                                Button("\(action.title) · \(audioRouteLabel(route, bluetoothName: call.bluetoothRouteName))") {
                                                    pairing.performRemoteCallAction(action, route: route)
                                                }
                                            }
                                        } label: {
                                            Image(systemName: "speaker.wave.2.fill")
                                        }
                                        .menuStyle(.borderlessButton)
                                        .menuIndicator(.visible)
                                        .fixedSize()
                                        .help("Answer on a chosen audio output")
                                    }
                                    .frame(maxWidth: .infinity)
                                    .disabled(call.actionSent)
                                } else {
                                    Button(action.title) {
                                        pairing.performRemoteCallAction(action)
                                    }
                                    .buttonStyle(CallActionButtonStyle(color: callActionColor(action.title)))
                                    .frame(maxWidth: .infinity)
                                    .disabled(call.actionSent)
                                }
                            }
                        }
                    }
                }
                .padding(16)
            } else if let finished = pairing.finishedRemoteCall {
                HStack(spacing: 12) {
                    Image(systemName: finished.outcome == .missed ? "phone.arrow.down.left" : "phone.down.fill")
                        .font(.title2)
                        .foregroundStyle(Ink.muted)
                        .frame(width: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(finishedRemoteCallTitle(finished.outcome))
                            .font(.headline)
                        Text(finished.caller.isEmpty ? finished.applicationName : finished.caller)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
            }
        }
        .frame(width: callOverlayWidth, height: isCompact ? callOverlayCompactHeight : callOverlayFullHeight)
        // Reskin: an opaque Ink card with a hairline, like the panel's cards.
        .background(Ink.panel, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Ink.line)
        }
        .foregroundStyle(Ink.ink)
    }

    /// One line for a call in progress: who, expand, and its first action (Hang Up).
    @ViewBuilder
    private func compactCall(_ call: RemoteCallStatus) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "phone.fill")
                .font(.title3)
                .foregroundStyle(Ink.ink)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(remoteCallStatusTitle(call.type))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(call.caller.isEmpty ? call.applicationName : call.caller)
                    .font(.headline)
                    .lineLimit(1)
            }
            Spacer()
            if let action = orderedCallActions(call.actions).first {
                Button(action.title) {
                    pairing.performRemoteCallAction(action)
                }
                .buttonStyle(CallActionButtonStyle(color: callActionColor(action.title)))
                .frame(width: 96)
                .disabled(call.actionSent)
            }
            Button {
                pairing.toggleCallOverlayExpanded()
            } label: {
                Image(systemName: "chevron.down.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Show all call controls")
        }
        .padding(.horizontal, 16)
    }

    /// Call colours, the one exception to "no green": answer green, end red, everything else Ink.
    private func callActionColor(_ title: String) -> Color {
        if NotchCall.isAnswer(title) { return Color(nsColor: .systemGreen) }
        if NotchCall.isEnd(title) { return Color(nsColor: .systemRed) }
        return Ink.chip
    }
}

// BRIDGEY CALL CONTINUITY: presentation only - never invents a device name Android didn't report.
func audioRouteLabel(_ route: String, bluetoothName: String?) -> String {
    switch route {
    case "EARPIECE": return "Phone"
    case "SPEAKER": return "Speaker"
    case "BLUETOOTH": return bluetoothName ?? "Bluetooth"
    default: return route
    }
}

private struct CallActionButtonStyle: ButtonStyle {
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 38)
            .background(
                color.opacity(configuration.isPressed ? 0.72 : 1),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// orderedCallActions lives in Calls.swift alongside the rest of the call-domain logic.
