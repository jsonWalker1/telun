# Current UI inventory (measured 2026-11-01)

Facts from the code; re-measure before relying on counts.

## macOS
| Surface | Implementation | Notes |
|---|---|---|
| Menu bar extra | `MenuBarExtra("Bridgey", systemImage:)` with `.menuBarExtraStyle(.window)`, panel width 340 pt (`MenuBarPanelSurface.swift:14`) | Symbol: `link.circle` (idle), `link.circle.fill` (connected), `arrow.up.arrow.down.circle.fill` (file transfer) — `BridgeyApp.swift:57–61` |
| Panel content | Device list (several devices), selected device card, telemetry, media, calls, verification prompt card, "Nearby devices" when idle | `BridgeyApp.swift`, `DeviceListView.swift`, `QuickActionsView.swift` |
| Settings window | A custom `NSWindow` ("Bridgey Settings", not a SwiftUI `Settings` scene; no ⌘, shortcut found) hosting one grouped `Form`, 560×620, opened from the panel; per-device `DisclosureGroup` with feature toggles and "Forget device" at the bottom | `BridgeyApp.swift:691–875` |
| Trusted-device data | Registry stores `platform` and `lastSeen` (`MacTrustRegistry.swift:7, 10`) but the UI shows only the name | `Pairing.swift` `trustedDevices` |
| Screen share window | Separate window, min width 240 | `ScreenShareWindow.swift` |
| Alerts/sheets | 2 uses of alert/sheet/confirmationDialog in the main sources | grep |

Tokens in use: text styles mostly semantic (`.caption` 81×, `.headline` 11×, `.subheadline` 6×, `.title`,
`.callout`) plus a few fixed sizes (15, 16, 20, 32 pt; a 32 pt monospaced code); foreground mostly
`.secondary`; accent via `Color.accentColor`; status colours `.green` (connected dot), `.orange`
(warning), `.red` (errors). Corner radii in use: 8, 9, 10, 12, 14, 16, 20 (no scale). Padding: 10, 12, 14, 16, 24.

SF Symbols in use (≈19): `xmark.circle.fill` (Disconnect, icon-only with tooltip), `chevron.right`
(details), `exclamationmark.triangle.fill` ("Couldn't connect"), `smartphone`, `gearshape`,
`bell.badge`, media transport symbols, `link.circle.fill`, `internaldrive`, …

Accessibility: **4** `accessibilityLabel/Hint/Value/Element` uses in all macOS sources. Icon-only
buttons rely on `.help()` tooltips. Keyboard shortcuts in views: **0** (a global hotkey exists in
`GlobalHotKey.swift`).

Localisation: `macos/Resources/en.lproj`, `ru.lproj` via `Localization.swift` (`L10n`).

## Android
| Surface | Implementation | Notes |
|---|---|---|
| App | Single `MainActivity.kt` with Compose, Material 3 1.3.1, `Scaffold` | No navigation library |
| Theme | Fixed purple schemes: light primary `#6046B6`, dark primary `#D0BCFF`; no dynamic colour; `isSystemInDarkTheme()` | `MainActivity.kt:84–101, 438–439` |
| Dialogs | Material `AlertDialog` (verification "Verify this device"), permission prompts enum | `MainActivity.kt` |
| Paired devices | Cards with name, 8-char id prefix, feature switches, "Forget device" text button (error colour); also "Forget <name>" on the main device screen next to "Turn off Bridgey" | `MainActivity.kt:1015–1045, 1306–1311` |

Tokens in use: typography `bodySmall` 22×, `bodyMedium` 14×, `labelMedium` 10×, `titleMedium` 9×;
shapes `RoundedCornerShape` 14, 16, 18 (7×), 20 (6×), 24, 28 dp; spacing 2, 3, 6, 8, 10, 12, 16 dp;
padding 18, 20 dp. No Material icons found in `MainActivity.kt`.

Accessibility: 6 `contentDescription`/`semantics` uses. Localisation: `values/` and `values-ru/`, but
`MainActivity.kt` has **56** hard-coded `Text("…")` strings and only 4 `stringResource` calls, so most
of the UI is not translatable.

App icon: `branding/bridgey-app-icon-master.png`; Android icon background `#06164F` (`colors.xml`).
The brand colour differs by surface (icon navy, Android purple, Mac system accent) — open decision.
