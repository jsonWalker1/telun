# Design system report

Location: `agent-knowledge/ux-designer/bridgey-design-system/` (v0.1, 2026-11-01). Status: guidance for
agents; **no UI code was changed.**

## Method
1. Measured the current UI from code (`agent-knowledge/ux-designer/CURRENT_UI_INVENTORY.md`).
2. Read 32 Apple HIG pages and 4 Android design-related pages (dates in the register).
3. Wrote tokens as **roles mapped to platform APIs** (SwiftUI text styles and semantic colours;
   `MaterialTheme` roles), so the system follows each platform rather than imposing a custom look.
4. Did not invent brand colours, fonts or component styles.

## What the current UI does well
- macOS already uses semantic text styles and `.secondary` hierarchy almost everywhere, SF Symbols, the
  system accent colour, a grouped `Form` for Settings, and a template menu bar symbol that changes with
  state.
- Android uses Material 3 components and roles, follows system dark theme.

## Gaps found (measured), with the design-system answer
| Gap | Evidence | Design system |
|---|---|---|
| Accessibility almost absent | 4 accessibility modifiers (macOS), 6 (Android); icon-only Disconnect button | ACCESSIBILITY A1–A10 with SwiftUI/Compose notes |
| Status partly by colour | green dot for connected | TOKENS §3: status = colour **plus** text/symbol |
| No spacing/radius scale | macOS radii 8, 9, 10, 12, 14, 16, 20; Android 14–28 dp | TOKENS §4–§5 (4-pt grid, 3 radius roles) |
| Settings is one long form; Forget hidden in a disclosure | `BridgeyApp.swift:728–875` | MACOS §3: panes with a Devices pane; interim: move Paired devices up |
| Panel vs HIG "menu, not popover" | `.menuBarExtraStyle(.window)` | MACOS §2: keep panel (justified by live content) with constraints: glanceable, no destructive actions, nothing only in the panel |
| Destructive actions without confirmation; Android "Forget" next to "Turn off Bridgey" | baseline UX review | CROSS_PLATFORM §4, MACOS §5, ANDROID §4–§5 |
| Android strings hard-coded | 56 `Text("…")` vs 4 `stringResource` | ANDROID §8 |
| Android ignores dynamic colour; brand differs per surface | `MainActivity.kt:84–101`; icon navy `#06164F` | Open decision D4 |
| Edge-to-edge enforced at target 36 | Android docs | ANDROID §3 |

## macOS-native work
Menu bar extra rules and the Bridgey panel decision; Settings window structure per HIG; sheets, popovers,
panels, alerts (including the verified HIG rule that Cancel must not be the default button and when the
destructive style applies); notifications; permission flows for System Settings–granted permissions;
keyboard (⌘, Esc, Full Keyboard Access); writing style (title case, ellipsis, verbs); typography (macOS
text styles, no Dynamic Type, 13 pt default, 10 pt minimum); materials and desktop tinting; no in-app
appearance setting.

## Android-native work
Material 3 roles and dynamic colour (proposal); edge-to-edge and insets; cards and overflow menus for
device actions; dialogs and snackbars (no Undo for Forget); runtime and special-access permission flows
per Android guidance; foreground-service notification wording and channels; localisation; sentence case.

## Cross-platform identity
One concept model and glossary; a shared state table for connectivity and trust; identical consequence
text for Forget; the same permission pattern; multi-device naming of targets; a 5-point consistency
checklist.

## Not done (needs decisions or code work)
- Applying the system to the code (separate, approved UI work).
- Brand colour decision (D4), Settings panes vs interim (D5), "show menu bar extra" setting.
- Visual verification: the agents cannot render the app; screenshots in Light/Dark/Increased Contrast are
  part of every UX validation.
