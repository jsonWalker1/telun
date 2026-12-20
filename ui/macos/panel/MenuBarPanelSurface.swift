import SwiftUI

/// A menu-bar window must report its content height, not accept the previous
/// (often much taller) connection state's window-height proposal.
struct MenuBarPanelSurface<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        if #available(macOS 26, *) {
            // Liquid Glass drawn by the panel itself, on a cleared window (PanelClearWindow).
            sized
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .background(PanelClearWindow())
        } else {
            sized.background(PanelMenuMaterial().ignoresSafeArea())
        }
    }

    private var sized: some View {
        content
            .frame(width: PanelMetrics.width, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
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
