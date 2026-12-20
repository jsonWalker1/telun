import SwiftUI

/// MD-4: the connected devices, one row each; tapping a row selects that device (UI state only).
/// Knows nothing about features: it lists devices and changes `selection`.
struct DeviceListSection: View {
    let items: [DeviceListItem]
    @ObservedObject var selection: DeviceSelection

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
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
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if item.needsAttention { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color(nsColor: .systemOrange)) }
                // Selected = a checkmark, like a menu's checked item (not a fill alone).
                if selected { Image(systemName: "checkmark").font(.caption.weight(.semibold)) }
            }
        }
        .buttonStyle(PanelRowButtonStyle(minHeight: 36))
        .accessibilityLabel("\(item.name), \(item.detail), \(item.statusText)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
