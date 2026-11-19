import AppKit
import SwiftUI

/// Notch island N1 (docs/reskin.md §4.1): the overview opened by a click. Top band at notch level
/// (device left of the camera, state right of it), the device selector, the selected device's
/// commands as tiles, and a footer. Reads only AppState; acts only through AppActions.
@MainActor
final class NotchOverviewModel: ObservableObject {
    @Published var isOpen = false
}

struct NotchOverviewView: View {
    @ObservedObject var model: NotchOverviewModel
    @ObservedObject var appState: AppStateStore
    @ObservedObject var selection: DeviceSelection
    let notch: NotchGeometry
    let size: CGSize
    let actions: AppActions
    let onClose: () -> Void
    let onOpenSettings: () -> Void
    /// The content's height, so the shape fits it (taller with a player, shorter without).
    let onHeight: (CGFloat) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var state: AppState { appState.state }
    private var connected: [DeviceState] { state.connectedDevices }
    private var selected: DeviceState? {
        let context = SelectedDeviceContext.make(items: connected.map(\.item),
                                                 selectedDeviceID: selection.selectedDeviceID,
                                                 routedDeviceID: state.routedDeviceID)
        return (context.selected ?? context.routed).flatMap { state.device($0.deviceID) } ?? connected.first
    }
    private var wing: CGFloat { max(0, (size.width - notch.width) / 2) }

    var body: some View {
        VStack(spacing: 0) {
            band
            VStack(alignment: .leading, spacing: Ink.Spacing.section) {
                if connected.count > 1 { selector }
                if let selected {
                    tiles(for: selected)
                } else {
                    emptyState
                }
                footer
            }
            .padding(.horizontal, 22)
            .padding(.top, 10)
            .padding(.bottom, 16)
        }
        .frame(width: size.width)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { proxy in
            Color.clear.preference(key: NotchOverviewHeightKey.self, value: proxy.size.height)
        })
        .onPreferenceChange(NotchOverviewHeightKey.self) { onHeight($0) }
        .frame(width: size.width, height: size.height, alignment: .top)
        .foregroundStyle(Ink.ink)
        .environment(\.colorScheme, .dark)
        // Content never stretches: it fades in after the shape starts to grow and out before it shrinks.
        .opacity(model.isOpen ? 1 : 0)
        .scaleEffect(model.isOpen || reduceMotion ? 1 : 0.94, anchor: .top)
        .blur(radius: model.isOpen || reduceMotion ? 0 : 6)
        .animation(model.isOpen ? .easeOut(duration: 0.2).delay(0.08) : .easeIn(duration: 0.13), value: model.isOpen)
        .onChange(of: model.isOpen) { open in
            // Telemetry (battery) is sampled only while something shows it.
            actions.panelShows(open ? selected?.id : nil)
        }
        .onChange(of: selection.selectedDeviceID) { _ in
            if model.isOpen { actions.panelShows(selected?.id) }
        }
    }

    // MARK: Top band: left and right of the camera, notch height

    private var band: some View {
        let (dot, words) = headerStatus
        return Button(action: onClose) {
            HStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: selected.map { glyph(for: $0.item) } ?? "link")
                        .font(.system(size: 12, weight: .medium))
                    Text(selected?.item.name ?? ProductName.display)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                }
                .frame(width: wing - 24, alignment: .leading)
                .padding(.leading, 24)
                Color.clear.frame(width: notch.width)
                HStack(spacing: 6) {
                    InkStatusDot(status: dot)
                    Text(selected.map(DeviceBand.statusLine) ?? words)
                        .font(.system(size: 12))
                        .foregroundStyle(Ink.muted)
                        .lineLimit(1)
                }
                .frame(width: wing - 24, alignment: .trailing)
                .padding(.trailing, 24)
            }
            .frame(height: notch.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(selected.map(DeviceBand.accessibilityLabel) ?? "\(ProductName.display), \(words)")
        .accessibilityHint("Closes the overview")
    }

    private var headerStatus: (InkStatus, String) {
        DeviceBand.status(connected: connected.count,
                          attention: !state.attentionDevices.isEmpty || state.identityRecovery != nil,
                          connecting: { if case .connecting = state.pairingFlow { return true }; return false }())
    }

    private func glyph(for item: DeviceListItem) -> String {
        item.platform == .android ? "smartphone" : "laptopcomputer"
    }

    // MARK: Device selector (2+ connected): the panel's selection, never a "main" device

    private var selector: some View {
        HStack(spacing: 6) {
            ForEach(connected) { device in
                let isSelected = device.id == selected?.id
                Button { selection.selectedDeviceID = device.id } label: {
                    Text(device.item.name)
                        .font(.caption)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(isSelected ? Ink.chip : Color.clear,
                                    in: RoundedRectangle(cornerRadius: Ink.Radius.button, style: .continuous))
                        .overlay(alignment: .bottom) {
                            if isSelected { Rectangle().fill(Ink.filament).frame(height: 2).padding(.horizontal, 8) }
                        }
                }
                .buttonStyle(.plain)
                .foregroundStyle(isSelected ? Ink.ink : Ink.muted)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    // MARK: Tiles: the same commands, order, symbols and labels as the panel

    private func tiles(for device: DeviceState) -> some View {
        HStack(spacing: 8) {
            ForEach(device.commands, id: \.self) { command in
                let look = command.look(deviceName: device.item.name)
                Button {
                    onClose()
                    actions.perform(command, on: device.id)
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: look.icon).font(.system(size: 16))
                        Text(look.title.replacingOccurrences(of: "…", with: "")).font(.caption).foregroundStyle(Ink.muted).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 58)
                    .background(Ink.chip, in: RoundedRectangle(cornerRadius: Ink.Radius.tile, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(look.help.isEmpty ? look.title : look.help)
            }
        }
    }

    private var emptyState: some View {
        Text(state.attentionDevices.isEmpty ? "No device connected" : "A device needs attention. Open \(ProductName.display) in the menu bar to fix it.")
            .font(.callout)
            .foregroundStyle(Ink.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Footer: one notice line, Settings…, Open Bridgey…

    private var footer: some View {
        HStack(spacing: 10) {
            Text(state.notices.clipboard ?? state.notices.ping ?? state.notices.call ?? "")
                .font(.caption)
                .foregroundStyle(Ink.muted)
                .lineLimit(1)
            Spacer()
            Button("Settings…") { onClose(); onOpenSettings() }
        }
        .buttonStyle(InkChipButtonStyle())
        .font(.caption)
    }
}

private struct NotchOverviewHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
