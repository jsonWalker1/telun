import XCTest
@testable import BridgeyMac

/// Reskin §3: the Ink pairs the UI relies on stay readable (WCAG 2.x contrast).
final class InkThemeTests: XCTestCase {
    private func ratio(_ a: Ink.Token, _ b: Ink.Token, high: Bool = false) -> Double {
        high ? Ink.contrast(a.highContrastTone, b.highContrastTone) : Ink.contrast(a.tone, b.tone)
    }

    func testTextIsReadableOnEveryInkSurface() {
        for surface in [Ink.Token.paper, .panel, .chip] {
            XCTAssertGreaterThanOrEqual(ratio(.ink, surface), 7, "ink on \(surface)")
            XCTAssertGreaterThanOrEqual(ratio(.muted, surface), 4.5, "muted on \(surface)")
        }
    }

    func testThePrimaryButtonLabelIsPaperOnFilament() {
        XCTAssertGreaterThanOrEqual(ratio(.paper, .filament), 7)
        // White on filament would be unreadable: the reason for InkPrimaryButtonStyle.
        XCTAssertLessThan(Ink.contrast(Ink.Tone(hex: 0xFFFFFF), Ink.Token.filament.tone), 1.5)
    }

    func testIncreaseContrastLightensSeparatorsAndSecondaryText() {
        XCTAssertGreaterThanOrEqual(ratio(.line, .panel, high: true), 2.5)
        XCTAssertGreaterThan(ratio(.muted, .panel, high: true), ratio(.muted, .panel))
        XCTAssertEqual(Ink.Token.ink.highContrastTone, Ink.Token.ink.tone)
    }

    func testTheContrastFormulaMatchesKnownValues() {
        XCTAssertEqual(Ink.contrast(Ink.Tone(hex: 0xFFFFFF), Ink.Tone(hex: 0x000000)), 21, accuracy: 0.01)
        XCTAssertEqual(Ink.contrast(Ink.Tone(hex: 0x777777), Ink.Tone(hex: 0x777777)), 1, accuracy: 0.001)
    }
}
