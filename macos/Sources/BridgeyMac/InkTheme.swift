import AppKit
import SwiftUI

/// Reskin (docs/reskin.md §3): the Telun Ink palette, always dark. Every Bridgey colour comes from here.
enum Ink {
    /// An sRGB colour as 0xRRGGBB, kept as a value so contrast can be checked in tests.
    struct Tone: Equatable {
        let hex: UInt32

        var red: Double { Double((hex >> 16) & 0xFF) / 255 }
        var green: Double { Double((hex >> 8) & 0xFF) / 255 }
        var blue: Double { Double(hex & 0xFF) / 255 }

        /// WCAG relative luminance.
        var luminance: Double {
            func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }

        var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
    }

    static func contrast(_ a: Tone, _ b: Tone) -> Double {
        let (light, dark) = a.luminance > b.luminance ? (a, b) : (b, a)
        return (light.luminance + 0.05) / (dark.luminance + 0.05)
    }

    enum Token: CaseIterable {
        case paper, panel, chip, line, ink, muted, filament, notch

        var tone: Tone {
            switch self {
            case .paper: Tone(hex: 0x0E0F12)
            case .panel: Tone(hex: 0x16171B)
            case .chip: Tone(hex: 0x212328)
            case .line: Tone(hex: 0x2A2C32)
            case .ink: Tone(hex: 0xECE7DD)
            case .muted: Tone(hex: 0x9B9CA4)
            case .filament: Tone(hex: 0xF1ECE2)
            case .notch: Tone(hex: 0x000000)
            }
        }

        /// Increase Contrast: separators and secondary text get lighter; the rest stays.
        var highContrastTone: Tone {
            switch self {
            case .line: Tone(hex: 0x5A5C64)
            case .muted: Tone(hex: 0xC8C9CF)
            default: tone
            }
        }

        var color: Color {
            let normal = tone.nsColor
            let high = highContrastTone.nsColor
            guard normal != high else { return Color(nsColor: normal) }
            return Color(nsColor: NSColor(name: nil) { _ in
                NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? high : normal
            })
        }
    }

    static let paper = Token.paper.color
    static let panel = Token.panel.color
    static let chip = Token.chip.color
    static let line = Token.line.color
    static let ink = Token.ink.color
    static let muted = Token.muted.color
    static let filament = Token.filament.color
    static let notch = Token.notch.color

    enum Radius {
        static let card: CGFloat = 10
        static let tile: CGFloat = 8
        static let button: CGFloat = 6
    }

    enum Spacing {
        static let panel: CGFloat = 16
        static let card: CGFloat = 12
        static let section: CGFloat = 12
    }

    /// Decision 1, revised 2026-11-20: the menu bar panel follows the system appearance like every
    /// other menu bar extra (native glass); the Ink windows stay dark one by one (`darkWindow`).
    @MainActor static func applyAppearance() {
        NSApplication.shared.appearance = nil
    }

    /// The Ink windows (notch island, call overlay, Settings, QR pairing, transfers, screen) stay dark
    /// in Light mode too.
    @MainActor static func darkWindow(_ window: NSWindow) {
        window.appearance = NSAppearance(named: .darkAqua)
    }
}

/// The status dot (8 pt), always shown next to words, hidden from VoiceOver.
enum InkStatus: Equatable {
    case connected, connecting, notConnected, attention
}

struct InkStatusDot: View {
    let status: InkStatus

    var body: some View {
        Group {
            switch status {
            case .connected:
                Circle().fill(Ink.filament)
            case .connecting:
                Circle().strokeBorder(Ink.filament, lineWidth: 1.5)
            case .notConnected:
                Circle().strokeBorder(Ink.muted, lineWidth: 1.5)
            case .attention:
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(Color(nsColor: .systemOrange))
            }
        }
        .frame(width: status == .attention ? 12 : 8, height: status == .attention ? 12 : 8)
        .accessibilityHidden(true)
    }
}

/// Filament fill, paper label (≈ 15:1). Never a system prominent button tinted filament.
struct InkPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(Ink.paper)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Ink.filament.opacity(configuration.isPressed ? 0.8 : 1),
                        in: RoundedRectangle(cornerRadius: Ink.Radius.button, style: .continuous))
            .opacity(isEnabled ? 1 : 0.4)
    }
}

/// Secondary actions and former text links: chip fill, ink label.
struct InkChipButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout)
            .foregroundStyle(Ink.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(configuration.isPressed ? Ink.line : Ink.chip,
                        in: RoundedRectangle(cornerRadius: Ink.Radius.button, style: .continuous))
            .overlay {
                if contrast == .increased {
                    RoundedRectangle(cornerRadius: Ink.Radius.button, style: .continuous).strokeBorder(Ink.muted, lineWidth: 1)
                }
            }
            .opacity(isEnabled ? 1 : 0.4)
    }
}

/// An opaque Ink card (panel fill, radius 10); Increase Contrast adds a 1 pt muted stroke.
struct InkCard: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .padding(Ink.Spacing.card)
            .background(Ink.panel, in: RoundedRectangle(cornerRadius: Ink.Radius.card, style: .continuous))
            .overlay {
                if contrast == .increased {
                    RoundedRectangle(cornerRadius: Ink.Radius.card, style: .continuous).strokeBorder(Ink.muted, lineWidth: 1)
                }
            }
    }
}

extension View {
    func inkCard() -> some View { modifier(InkCard()) }
}

/// A 1 px separator in `line` (the panel's dividers).
struct InkHairline: View {
    var body: some View {
        Rectangle().fill(Ink.line).frame(height: 1).accessibilityHidden(true)
    }
}
