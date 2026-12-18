import AppKit
import SwiftUI

/// The menu bar panel as a native menu (ux-designer redesign, 2026-11-20): glass from the system,
/// flush rows that highlight on hover, Control-Center-style round actions, section headers and
/// inset separators. System semantic colours only, so it follows Light / Dark like other extras.

enum PanelMetrics {
    static let width: CGFloat = 320
    /// Content inset from the panel edge; row highlights sit 5 pt in, their content 9 pt further.
    static let inset: CGFloat = 14
    static let highlightInset: CGFloat = 5
}

/// A full-width menu-like row: hover and pressed highlight (rounded, inset like NSMenu).
struct PanelRowButtonStyle: ButtonStyle {
    var minHeight: CGFloat = 24

    func makeBody(configuration: Configuration) -> some View {
        PanelRowBody(configuration: configuration, minHeight: minHeight)
    }

    private struct PanelRowBody: View {
        let configuration: ButtonStyleConfiguration
        let minHeight: CGFloat
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            configuration.label
                .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
                .padding(.horizontal, PanelMetrics.inset - PanelMetrics.highlightInset)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
                .background {
                    if isEnabled && (hovering || configuration.isPressed) {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(configuration.isPressed ? 0.16 : 0.10))
                            .overlay {
                                if contrast == .increased {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.secondary, lineWidth: 1)
                                }
                            }
                    }
                }
                .padding(.horizontal, PanelMetrics.highlightInset)
                .opacity(isEnabled ? 1 : 0.4)
                .onHover { hovering = $0 }
        }
    }
}

/// A Control-Center-style action: a 32 pt circle with a symbol, a caption under it.
struct PanelRoundAction: View {
    let title: String
    let symbol: String
    let label: String
    var active = false
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(active ? Color.white : Color.primary)
                    .frame(width: 32, height: 32)
                    .background(active ? Color.accentColor : Color.primary.opacity(hovering ? 0.16 : 0.10), in: Circle())
                    .overlay { if contrast == .increased { Circle().strokeBorder(.secondary, lineWidth: 1) } }
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity, minHeight: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(label.isEmpty ? title : label)
    }
}

/// A grey semibold section header ("Nearby", "Needs Attention", "Incoming Call"…).
struct PanelSectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, PanelMetrics.inset)
            .padding(.top, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The system separator, inset like NSMenu's.
struct PanelSeparator: View {
    var body: some View {
        Divider()
            .padding(.horizontal, PanelMetrics.inset)
            .padding(.vertical, 5)
    }
}

/// Content that is not a row (text, players, buttons) gets the row content inset.
extension View {
    func panelInset() -> some View { padding(.horizontal, PanelMetrics.inset) }
}

/// macOS 13–25: the menu material behind the panel (macOS 26+ draws Liquid Glass itself).
struct PanelMenuMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .menu
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// macOS 26+: the MenuBarExtra window draws its own opaque-looking menu material (a grey slab over
/// dark windows). This clears the window and hides that material so the panel's own Liquid Glass
/// (`glassEffect`) is what you see, as in Control Center.
struct PanelClearWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { ClearingView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ClearingView: NSView {
        /// MenuBarExtra keeps its window at the height of the tallest state it has shown (605 pt for a 375 pt
        /// panel) and centres the panel in it, so the panel hangs well below the menu bar. This view lies behind
        /// the panel and has its size: the window follows it, its top edge (under the menu bar) staying put.
        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            DispatchQueue.main.async { [weak self] in self?.fitWindow() }
        }

        private func fitWindow() {
            guard let window, bounds.height > 0 else { return }
            let frame = window.frame
            guard abs(frame.height - bounds.height) > 0.5 else { return }
            window.setFrame(NSRect(x: frame.minX, y: frame.maxY - bounds.height, width: frame.width, height: bounds.height),
                            display: true)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.isOpaque = false
            window.backgroundColor = .clear

            // MenuBarExtra puts its own background under the content as plain graphics views (a backdrop,
            // an opaque #181818 fill and a tint layer): hide them so only the panel's glass remains.
            window.contentView?.subviews
                .filter { String(describing: type(of: $0)).contains("NSGraphicsView") }
                .forEach { $0.isHidden = true }
        }
    }
}
