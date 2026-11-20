import SwiftUI

/// A menu-bar window must report its content height, not accept the previous
/// (often much taller) connection state's window-height proposal.
struct MenuBarPanelSurface<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .frame(width: PanelMetrics.width, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            // macOS 26+ draws the MenuBarExtra window as Liquid Glass; older releases get the menu material.
            .background {
                if #unavailable(macOS 26) { PanelMenuMaterial().ignoresSafeArea() }
            }
    }
}

struct FileTransfersSummaryButton: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // Keep Spacer horizontal: a multi-view button label has no explicit
            // layout axis and must not participate in the panel's vertical sizing.
            HStack {
                Text("File Transfers")
                Spacer()
                Text("\(count)").foregroundStyle(.secondary)
            }
        }
        .buttonStyle(PanelRowButtonStyle())
    }
}
