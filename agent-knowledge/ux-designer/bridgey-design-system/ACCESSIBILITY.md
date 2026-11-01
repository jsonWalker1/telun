# Accessibility

Baseline today (2026-11-01): 4 explicit accessibility modifiers in macOS sources, 6 on Android;
icon-only Mac buttons rely on tooltips. Every new or changed control must meet this document.

## 1. Requirements for every design (both platforms)
| # | Requirement | Source |
|---|---|---|
| A1 | Every interactive element has an accessible name that says what it does and to which device ("Disconnect MacBook Air") | HIG VoiceOver; Compose accessibility (UX-G4) |
| A2 | State changes are announced or exposed (connected, verifying, failed) | HIG VoiceOver; UX-G4 state descriptions |
| A3 | Nothing is conveyed by colour alone; status has text or a symbol shape | HIG Color "Inclusive color"; WCAG 2.2 SC 1.4.1 |
| A4 | Contrast: text ≥ 4.5:1 (large text ≥ 3:1); icons and control boundaries ≥ 3:1 | WCAG 2.2 SC 1.4.3, 1.4.11 |
| A5 | Size: macOS controls ≥ 20×20 pt (default 28×28); Android touch targets ≥ 48×48 dp | HIG Accessibility (Mobility); UX-G4 |
| A6 | Text: macOS minimum 10 pt (default 13); Android scales with font size up to 200% without clipping | HIG Accessibility (Vision); UX-G4 |
| A7 | Keyboard: every Mac control reachable with Full Keyboard Access; Esc cancels; don't override system shortcuts | HIG Accessibility (Speech), Keyboards |
| A8 | Grouping and order: related elements grouped so VoiceOver/TalkBack read them together (device name + status); headings for sections | HIG VoiceOver (Navigation); UX-G4 headings, merging |
| A9 | No auto-dismissing UI for things the user must act on (verification prompts, errors) | HIG Accessibility (Cognitive): minimise time-boxed elements |
| A10 | Motion optional: respect Reduce Motion / Remove animations; no information only in animation | HIG Motion |

## 2. macOS implementation notes (SwiftUI)
- Icon-only buttons: `.accessibilityLabel("Disconnect \(device.name)")`; keep `.help()` for the tooltip.
- Device rows: `.accessibilityElement(children: .combine)` so name + status read as one element.
- Status dot: hide the dot (`.accessibilityHidden(true)`) and expose the status text.
- Verification code: label it as digits ("Code 4 8 2 9 1 3").
- Test: VoiceOver (⌘F5) pass through the panel and Settings; Full Keyboard Access on; Increase Contrast
  and Reduce Transparency on; both Light and Dark.

## 3. Android implementation notes (Compose)
- `contentDescription` for icons with meaning; `null` only for decorative icons.
- `Modifier.semantics(mergeDescendants = true)` on device cards; `heading()` on section titles;
  `stateDescription` for switches and connection state.
- Minimum touch target 48 dp (Material components do this by default; custom clickables must too).
- Test: TalkBack pass; font size at maximum and display size large; dark theme; Accessibility Scanner.

## 4. Review checklist (ux-designer report section "Accessibility")
For each new or changed control: name (A1), state (A2), colour independence (A3), size (A5), keyboard or
focus order (A7, A8), and how to test it.
