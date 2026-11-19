import SwiftUI

/// MD-4: the connected devices, one row each; tapping a row selects that device (UI state only).
/// Knows nothing about features: it lists devices and changes `selection`.
struct DeviceListSection: View {
    let items: [DeviceListItem]
    @ObservedObject var selection: DeviceSelection

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Devices").font(.caption).foregroundStyle(Ink.muted)
            ForEach(items) { item in
                row(item)
            }
        }
    }

    private func row(_ item: DeviceListItem) -> some View {
        let selected = selection.selectedDeviceID == item.deviceID
        return Button {
            selection.selectedDeviceID = selected ? nil : item.deviceID
        } label: {
            HStack(spacing: 10) {
                Image(systemName: item.systemImage)
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name).font(.callout).lineLimit(1)
                    Text([item.detail, item.statusText].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(item.needsAttention ? Ink.ink : Ink.muted)
                }
                Spacer()
                if item.needsAttention { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color(nsColor: .systemOrange)) }
                if selected { Image(systemName: "checkmark").foregroundStyle(Ink.filament) }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Ink.ink)
        // Selected = chip fill + a 2 pt filament bar: shape, not only a fill that barely differs.
        .background(selected ? Ink.chip : Ink.panel, in: RoundedRectangle(cornerRadius: Ink.Radius.tile, style: .continuous))
        .overlay(alignment: .leading) {
            if selected { Rectangle().fill(Ink.filament).frame(width: 2).padding(.vertical, 6) }
        }
        .accessibilityLabel("\(item.name), \(item.detail), \(item.statusText)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
