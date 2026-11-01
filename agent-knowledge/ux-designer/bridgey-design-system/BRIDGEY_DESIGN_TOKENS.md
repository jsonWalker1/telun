# Bridgey design tokens

Tokens are **roles**. Each role maps to a platform API. Use the API, not the literal value. Values are
listed only for reference and review. Current-code deviations are in `../CURRENT_UI_INVENTORY.md`.

## 1. Platform foundations
| | macOS | Android |
|---|---|---|
| Font | System font (SF Pro) via SwiftUI text styles | Roboto via `MaterialTheme.typography` (M3 default) |
| Colour | Semantic system colours; user's accent colour | `MaterialTheme.colorScheme` roles; dynamic colour on API 31+ (proposed) |
| Appearance | Follows system Light/Dark/Auto; **no in-app appearance setting** (HIG Dark Mode) | Follows system dark theme |
| Shapes | System control shapes; custom surfaces use the radius roles below | `MaterialTheme.shapes` roles |

## 2. Typography roles
| Role | macOS (SwiftUI) | Android (M3) | Use |
|---|---|---|---|
| `title.window` | `.title2` / window title | `titleLarge` | Settings pane title, screen title |
| `title.section` | `.headline` | `titleMedium` | Section headers, device name in a card |
| `body` | `.body` (13 pt) | `bodyLarge` / `bodyMedium` | Primary content |
| `body.secondary` | `.callout` or `.subheadline` + `.secondary` | `bodyMedium` + `onSurfaceVariant` | Status lines ("Connected over Bluetooth") |
| `caption` | `.caption` (10 pt) | `bodySmall` / `labelSmall` | Metadata (last seen, id prefix) |
| `code` | `.system(.title, design: .monospaced)` | `headlineMedium` + `FontFamily.Monospace` | Verification code digits |
| `label.control` | system default for the control | `labelLarge` | Buttons |

Rules: macOS has no Dynamic Type; text styles have fixed sizes, default 13 pt, minimum 10 pt (HIG
Typography, Accessibility). Don't go below `.caption`. Android text must scale with the user's font size
(use `sp`; never fix heights that clip text). Avoid fixed point sizes on the Mac except the verification
code and large status glyphs.

## 3. Colour roles
| Role | macOS | Android | Meaning | Never |
|---|---|---|---|---|
| `accent` | `Color.accentColor` (user's choice) | `colorScheme.primary` | Interactive emphasis, selected device | status |
| `text.primary` / `.secondary` / `.tertiary` | `.primary` / `.secondary` / `.tertiary` | `onSurface` / `onSurfaceVariant` / `outline` | Hierarchy | — |
| `status.connected` | `Color.green` (system green) **plus** text or symbol | `colorScheme.primary` or `tertiary` **plus** text | Authenticated session now | colour alone |
| `status.warning` | `Color.orange` + `exclamationmark.triangle` | `colorScheme.tertiary` + icon + text | Degraded (BLE only, permission missing) | colour alone |
| `status.error` | `Color.red` + text | `colorScheme.error` / `onErrorContainer` | Failed action needing the user | informational text |
| `status.inactive` | `.secondary` | `onSurfaceVariant` | Offline, not connected | red |
| `destructive` | `Button(role: .destructive)` | `colorScheme.error` text button | Forget, remove | non-destructive actions |
| `surface.card` | system grouped background / `.background` material in the panel | `surfaceContainer*` roles | Grouping | custom hex |

Rules: use system colours, never hard-coded values on the Mac (HIG Color: "Avoid hard-coding system color
values"); don't redefine the meaning of a semantic colour; supply light, dark and increased-contrast
variants for any custom colour (HIG Color). Status is never colour alone (HIG Color "Inclusive color";
WCAG 1.4.1).

Brand: Android keeps its existing purple scheme (`#6046B6` light / `#D0BCFF` dark primary) as the
fallback until the brand decision is made; macOS uses the system accent. The app icon (`branding/`) is
the cross-platform brand mark. Do not introduce new brand colours.

## 4. Spacing (4-point grid)
| Token | Value | Use |
|---|---|---|
| `space.1` | 4 | icon–label gap, tight stacks |
| `space.2` | 8 | related items in a row or column |
| `space.3` | 12 | padding around bezeled controls (HIG Accessibility: ~12 pt), card inner padding (panel) |
| `space.4` | 16 | card inner padding (Settings, Android), section separation |
| `space.5` | 20 | Android screen margins / card padding |
| `space.6` | 24 | padding around non-bezeled elements (HIG Accessibility: ~24 pt), large section gaps |

Converge current values (macOS 10, 14; Android 3, 6, 10, 18) onto this scale when touching a view.
On the Mac, prefer `Form`, `List` and default `padding()` so the system decides spacing.

## 5. Radii and surfaces
| Token | macOS | Android |
|---|---|---|
| `radius.small` | 6 (badges, small chips) | `shapes.small` |
| `radius.card` | 10 (cards inside the 340-pt panel) | `shapes.medium` / `shapes.large` |
| `radius.container` | system (windows, sheets, popovers: never custom) | `shapes.extraLarge` (sheets, dialogs) |

Rules: one radius per level; nested surfaces use a smaller radius than their container. Mac surfaces
use system materials (`.regularMaterial`, the menu bar extra window background) rather than opaque custom
fills, so vibrancy, desktop tinting and newer system appearances apply (HIG Materials, Dark Mode).
Current code uses seven radii (8–20) on the Mac and six on Android; converge when touching a view.

## 6. Iconography
- macOS: **SF Symbols** only for interface icons (HIG SF Symbols; HIG The menu bar: menu bar extras are
  template images the system tints). Monochrome or hierarchical rendering; avoid multicolor except for status.
- Android: Material Symbols / `Icons.*` from Compose; no SF Symbols lookalikes.
- One concept = one symbol per platform. Proposed mapping:

| Concept | macOS symbol | Android icon |
|---|---|---|
| Bridgey (menu bar, idle/connected/transfer) | `link.circle` / `link.circle.fill` / `arrow.up.arrow.down.circle.fill` (existing) | app icon |
| Phone / Mac | `iphone`-style generic phone: use `smartphone` (existing) / `laptopcomputer` | `Icons.Outlined.PhoneAndroid` / `Icons.Outlined.Laptop` |
| Disconnect | text button "Disconnect" (preferred) or `xmark.circle.fill` **with label** | text button |
| Forget | text only ("Forget…") | text only |
| Warning | `exclamationmark.triangle.fill` (sparingly; HIG Alerts) | `Icons.Outlined.Warning` |
| Bluetooth link | `antenna.radiowaves.left.and.right` (proposal; verify in SF Symbols app) | `Icons.Outlined.Bluetooth` |

Icon-only buttons must have an accessibility label (see ACCESSIBILITY.md).

Dependency note: Bridgey depends on `androidx.compose.material3` only. `PhoneAndroid`, `Laptop` and
`Bluetooth` are in the **extended** Material icon set (`material-icons-extended`), which is not a
dependency today; using them means adding that dependency or importing the vector assets — a technical
decision. Verify every SF Symbol name in the SF Symbols app and check its minimum macOS version (13).

## 7. Motion
- Use system transitions (list insertion/removal, sheet presentation, disclosure). No custom decorative
  animation (HIG Motion: "Add motion purposefully").
- Respect Reduce Motion (macOS) and "Remove animations" (Android); never carry information only in motion.
- Progress: determinate when the size is known (file transfer), indeterminate only for unknown waits
  (HIG Progress indicators).
