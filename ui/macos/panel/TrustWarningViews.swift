import SwiftUI

// N4 follow-up: the one place that draws a TrustWarning. Every surface (menu panel, Settings → Devices, the
// notch overview) reads the SAME `AppState.trustWarnings` and draws it with these views; none keeps its own copy.

/// One warning, in the look of the panel's failure card: its own title, the message, a Dismiss that removes only
/// this warning.
struct TrustWarningCard: View {
    let warning: TrustWarning
    let onDismiss: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(warning.title, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            Text(warning.message).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Dismiss") { onDismiss(warning.id) }
            }
            .buttonStyle(.bordered).controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

/// All warnings, one card each, independent of the connection status.
struct TrustWarningList: View {
    let warnings: [TrustWarning]
    let onDismiss: (String) -> Void

    var body: some View {
        ForEach(warnings) { warning in
            TrustWarningCard(warning: warning, onDismiss: onDismiss)
        }
    }
}

/// The notch has little room: a single line says that something needs attention (the title for one warning, a
/// count for several) and Details expands the full cards in place. Hidden entirely when there is nothing.
struct NotchTrustWarnings: View {
    let warnings: [TrustWarning]
    let onDismiss: (String) -> Void
    @State private var expanded = false

    var body: some View {
        if let summary = TrustWarning.compactSummary(warnings) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.caption)
                    Text(summary).font(.caption).lineLimit(1)
                    Spacer(minLength: 8)
                    Button(expanded ? "Hide" : "Details") { expanded.toggle() }
                        .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                }
                if expanded {
                    TrustWarningList(warnings: warnings, onDismiss: onDismiss)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onChange(of: warnings.isEmpty) { _, empty in if empty { expanded = false } }
        }
    }
}
