# Reskin (roadmap phase 3): the plan

Status 2026-11-18: plan only, revised after the ux-designer check against the studies (report:
claude.ai/artifact/XgL5ojQoRNZ7cRDbsajhnK). M1 (receive like AirDrop) is wired in the working tree,
uncommitted, without tests. Nothing else is implemented.

## 1. Scope

The reskin changes how Bridgey looks and where it appears, not what the core does. It builds on the
state model from phase 2: every reskinned view reads only `AppState` and calls only `AppActions` /
`FeatureSurfaces` (`docs/ui-state-model.md`). Views that still need the coordinator (QR window and
screen, core-opened windows) keep their path and only get the new look.

Not changed: pairing, QR, handshake, crypto, trust, BLE admission, the wire protocol, core logic.
UI strings stay "Bridgey"; every product name a step adds or touches goes through `ProductName`, so a
later rename is a one-line change. No identifier, bundle ID or package is renamed.

Sources (untracked, `design/telun-brand-study/`), all read:

| Source | What it gives |
|---|---|
| `v3-notch/index.html` (artifact "Telun Notch v3") | **The selected Mac direction**: one black shape grown out of the notch, states, sizes, springs, rules |
| `v3-notch/android.html` (artifact "Telun Android Notch") | **The selected Android direction**: camera ring signals, ring → island |
| `IMPLEMENTATION_PROMPT.md` | Milestones M1–M8, corrections to the prototypes (priority, ring start angle, strobe bug) |
| `macos-integration/index.html` (artifact "Telun na Macu") | Native Mac homes (Share, Finder, notifications, Settings), phases, ux review |
| `v2-seam/` (research, board 11) | Notch feasibility: geometry, Spaces, full screen, focus, hit testing, accessibility |
| `README.md`, `research/*.md`, boards 06/09 (v1) | NSPanel sketch, no private APIs, Android system surfaces (ongoing notification, QS tile, share, Live Updates, CDM) |

## 2. Decisions so far (user, 2026-11-18)

1. Ink is always dark, also when macOS / Android are in light mode; no Sci-fi skin, no theme switch.
2. Connected = filled filament dot + words; no green.
3. M1 (quarantine, no Finder on receive) goes first.
4. Work continues on `feature/multi-device`.
5. **The notch is the core of the reskin and goes first.**
6. Displays without a notch (external monitor, older Macs): the menu bar icon and its panel stay
   the entry point. **Revised 2026-11-20 (user):** with Labs › "Also on displays without a notch"
   (on by default while the island is on) every such display also gets a virtual notch, a small
   drop (≈ 40 × 20 pt) at the top centre under its menu bar that grows into the same island.
7. Ink in every Bridgey window (panel, notch, Settings, QR pairing, transfers, call overlay).
8. The panel keeps the system material (dark); cards are opaque Ink.
9. The warning triangle stays system orange, its text Ink. Red only for errors and destructive actions.
10. Attention states (re-pair, lost identity) also post one system notification.
11. Call colours are the one exception to "no green": Accept / Answer = system green, Decline and
    End = system red. The active-call icon, voice bars and "Call ended" stay Ink.
12. The menu bar icon stays also when the notch island is on (the panel is the only full entry point).
13. Android: no "Activity" destination for now (Home + Settings). The ring's pending dot is static.
14. Notch overview tiles = the study's set from the same command model as the panel. No "Open
    Bridgey…" link (2026-11-19); the overview's height fits its content.

## 2a. Menu bar panel redesign (user + ux-designer, 2026-11-20)

The panel is a native menu now: system glass (Liquid Glass on macOS 26+, the menu material before),
no cards, flush rows that highlight on hover, the device as one row with an accent circle (outlined
over Bluetooth only), Control-Center-style round actions, section headers (Devices, Nearby, Needs
Attention, Incoming Call), inset system separators, the footer as menu rows (Settings… ⌘,, Pair New
Phone…, Quit Telun ⌘Q), width 320 pt. It **follows the system appearance** like other menu bar
extras; this revises decisions 1, 2, 7 and 8 for the panel only: the Ink windows (notch island,
call overlay, Settings, QR pairing, transfers, screen) stay dark one by one (`Ink.darkWindow`), and
"connected" in the panel is the system accent. Prototype: claude.ai/artifact/Tfvmjo7GBYyy924BZwiYtU.
§4.2 below describes the earlier Ink panel and is superseded.

## 2b. Sending by drag (user idea + ux-designer, 2026-11-20)

A file drag anywhere is noticed without permissions (the drag pasteboard is watched only while the
mouse button is down). Then: a small black circle per phone in a screen corner (Labs › "Drop
corner": off / bottom left / bottom right; 12 pt in from the visible frame, clear of the Dock and
Hot Corners) takes the drop and sends it; and the notch turns into a drop target that grows
**down** ("Drop to send" + the phone), because a drag reaching the top edge opens Mission Control.
Targets: Wi-Fi devices offering Send Files; the notch sends to the selected device or the only one,
never a guess. Share ▸ Telun (Share Extension), text Services, ⌃⌥⌘C and Android Direct Share stay
planned (prototype claude.ai/artifact/D3dodTPdnnN4CfwUoD328M).

## 3. Ink (both platforms)

| Token | Value | Increase Contrast | Use |
|---|---|---|---|
| paper | `#0E0F12` | same | window / screen background, panel with Reduce Transparency |
| panel | `#16171B` | + 1 pt muted stroke | cards |
| chip | `#212328` | + 1 pt muted stroke | buttons, tiles, selected row |
| line | `#2A2C32` | `#5A5C64` | separators |
| ink | `#ECE7DD` | same | text, icons |
| muted | `#9B9CA4` | `#C8C9CF` | secondary text |
| filament | `#F1ECE2` | same | the one highlight: connected, progress, focus, primary button fill |
| notch black | `#000000` | same | the notch shape (continuous with the hardware) |

- Text contrast passes (ink on panel ≈ 14.5:1, muted on panel ≈ 6.5:1). Fills differ by < 1.3:1
  (panel / chip / line) and filament vs ink ≈ 1.05:1, so **selection and state are shown by shape**
  (2 pt filament bar, ring, filled vs hollow dot), never by fill or colour alone.
- Primary button: filament fill, paper label (≈ 15:1), radius 6. Never a system prominent button
  tinted filament (white on filament ≈ 1.1:1). Secondary: chip button.
- Status dot 8 pt, hidden from VoiceOver, always next to words: connected = filled filament,
  connecting = 1.5 pt filament ring, not connected = 1.5 pt muted ring, attention = orange triangle.
  No pulse.
- System fonts (SF / Roboto), SF Symbols / Material icons. No emoji anywhere in the UI.
- One theme file per platform: `InkTheme.swift`, `InkTheme.kt`. No ad-hoc colours elsewhere.
- Shapes and spacing: Mac card radius 10, tile / thumbnail radius 8, button radius 6, card
  padding 12, section gap 12, panel padding 16. Android card radius 16 dp (today 28 dp), tile radius
  12 dp, card padding 16 dp, section gap 12 dp, touch targets ≥ 48 dp.

## 4. macOS

### 4.1 Notch island (M6) — first

Opt-in: General › "Notch island (beta)", default off; off = exactly today's behaviour. Active only on
a display with a notch (`safeAreaInsets.top > 0`); elsewhere the menu bar panel (4.2) is the UI.

**Shape and motion** (v3):
- One black shape continuous with the hardware notch; concave top fillets (6 px) meet the bezel,
  bottom corners have a smooth radius. Nothing may look like a window under the notch.
- Compact states keep notch height and change only width; only the overview and the expanded call
  grow down.
- Sizes are **ratios of the measured notch width** (the study's notch is ≈ 186×32 pt on a 14"
  MacBook Pro; its prototype draws in px at 1280/1512 scale, so prototype px are not points):

  | State | Width × notch | ≈ pt on 14" | Height |
  |---|---|---|---|
  | idle | 1.00 | 186 | notch |
  | hover | 1.05 | 195 | notch + 2 pt |
  | media | 1.56 | 290 | notch |
  | drop-ready | 1.38 | 256 | notch |
  | call | 1.92 | 356 | notch |
  | transfer, ended | 2.02 | 374 | notch |
  | sent | 1.76 | 327 | notch |
  | clipboard | 2.15 | 398 | notch |
  | arrive | 2.21 | 410 | notch |
  | drop | 2.55 | 473 | notch |
  | ringing | 2.68 | 496 | notch |
  | expanded call | 2.99 | 555 | 156 pt, r ≈ 28 |
  | overview | 3.57 | 662 | 243 pt, r ≈ 31 |

  At runtime all geometry comes from the screen (gap between `auxiliaryTopLeftArea` /
  `auxiliaryTopRightArea`, `safeAreaInsets.top`), never per model.
- Springs per axis: width k300/c26, height k260/c27 (settles slightly later, the notch "flows"
  down), radius k300/c30. Content never stretches: the old state blurs out in 130 ms, the new one
  fades in after 80 ms from scale .94.
- The only lasting animation: ringing breathes ±4 pt in width at 1.1 Hz. On arrival a Filament line
  runs once along the bottom edge. No timers or animation at rest.
- Reduce Motion: critically damped, no blur, no breathing. Increase Contrast: 1.5 pt outline.

**States and what they show** (left of the camera / right of the camera):

| State | Left | Right | Ends |
|---|---|---|---|
| idle | — (hardware notch only) | — | — |
| arrive | phone + name | battery | after 2.4 s |
| clipboard | where the clipboard came from | ⌘V | after 2.4 s |
| transfer | arrow + what is sent | percent + ring | "Sent" for 1.6 s |
| media | album art | equaliser | music stops |
| ringing | Decline (outer edge) + caller | device + Accept (outer edge) | answer / hang up |
| call | call time | voice | call ends ("Call ended" 1.6 s) |
| drop-ready / drop | mark / "Drop to send" | arrow / target device | drop |
| overview | phone in the top band | state + battery | click outside, Esc, top band |
| expanded call | caller | time; Mute, Audio on Mac, End | click outside, call ends |

**Priority** (the brief's, not the prototype's, plus the overview): ringing > expanded / active call
> drop target > overview > transients (arrive, clipboard, transfer / sent, ended) > media > idle.
- A drag never replaces ringing; ringing replaces an open overview.
- A click during a call opens the expanded call, not the overview.
- A transient never hides an active call (it waits or shows as a badge); while the overview is open
  it shows as the overview's notice line and does not close it.
- Transients wait while a menu is being tracked (the wings cover menu items); a click on a
  transient opens the overview.
- The overview opens only on click (or the keyboard path), closes on click outside, Esc, the top
  band.

**Hover**: a hint only (hover size) after ≈ 200 ms dwell; never while a menu is open or a drag is in
progress; never opens anything.

**Overview** (click):
- Top band: the device the panel has selected, with "Wi‑Fi · secure · 78 %" / "Bluetooth only".
  With 2+ devices the band shows the same selector as the panel (chips + 2 pt filament bar); no
  device is presented as "main". Attention shows "Needs attention" + an "Open Bridgey…" link.
- Player row.
- Tiles from the same command model, order, symbols and labels as the panel (study set: Clipboard,
  Send files, Ring, Link, Screen; only what the selected device supports). Tiles act on the
  selected device.
- Footer: one notice line and "Settings…". No "Open Bridgey…": MenuBarExtra cannot be opened
  programmatically (tried 2026-11-19); the menu bar icon is the way to the panel.
- The overview's height follows its content (short without a player, taller with one); the
  table's overview height is only the upper bound.

**Calls**:
- Ringing: Decline on the outer edge of the left wing, Accept on the outer edge of the right wing;
  the camera separates them. System green Accept, system red Decline (decision 11). Keyboard and
  VoiceOver reachable; also answerable from the system notification.
- Expanded call: caller, time, End (system red); Mute and "Audio on Mac" only if `AppActions`
  supports them (Mac call audio is a parked POC, so today: no "Audio on Mac").

**Accessibility**: the AX label changes per state; transients post a VoiceOver announcement; a
keyboard path opens the overview (the existing global hot key or a menu item); after closing, focus
returns to the previous app; Increase Contrast outline 1.5 pt muted.

**Brand asset**: the Thread mark (two dots + a line through the notch) as a template image, used in
drop-ready.

**Implementation**: one borderless, non-activating `NSPanel` per notched screen, framed from
`NSScreen.frame`, level above the menu bar, `canJoinAllSpaces + stationary + ignoresCycle`; one path
animated by springs (CAShapeLayer or a SwiftUI Shape driven by a display-link integrator that runs
only while moving); SwiftUI content. Clicks pass through outside the shape. Never key unless clicked.
Full screen: nothing shown; the call uses the existing `CallOverlayWindow` (a deliberate departure
from the study, which uses a notification there, to keep today's behaviour per the brief). Macs
without a notch: no shape at all (decision 6, a deliberate departure from the study's slide-down).
The menu bar icon stays (decision 12). AX element with words for every state; everything shown is also where macOS expects it (notification, Finder). Media gets
its own "Show music in notch" switch (the wings cover menu items). No private APIs; if public APIs
can't do it reliably, the feature is cut.

| Step | Content |
|---|---|
| N0 | Spike behind the setting: panel, geometry, shape + springs, idle / hover, click-through, level vs. menu bar, Spaces, full screen, screen changes. Tests: geometry, state priority. |
| N1 | Overview: top band with the device selector, player row, tiles, footer; keyboard path. |
| N2 | Transients: arrive (+ Filament line), clipboard, transfer / sent. |
| N3 | Calls: ringing, active, expanded, ended; replaces the call overlay on the notched display only. |
| N4 | Drop target; BLE-only device refused with the reason ("needs Wi‑Fi"). |
| N5 | Media, behind "Show music in notch". |

### 4.2 Menu bar panel in Ink (all displays; the only UI without a notch)

From the ux-designer review:
- Dark forced on the window (`darkAqua` + `colorScheme .dark`), so system controls are dark too.
  The menu bar glyph stays a template image (current set: `link.circle`, `link.circle.fill`,
  `arrow.up.arrow.down.circle.fill`), with an accessibility label naming the state.
- Header: "Bridgey" + status dot + words (Connected / 2 connected / Not connected / Needs
  attention). No app icon, no green dot.
- Device card (`panel`, radius 10, padding 12): glyph on a 32 pt chip square, name, **one** status
  line ("Wi‑Fi · secure · 78 %" / "Bluetooth only · 78 %"), chevron to details; player (44 pt art,
  filament progress, no tinted background); tiles in 4 columns (chip, radius 8, `.caption` labels).
  TCP/BLE detail, RAM, CPU, temperature, storage and Disconnect move to the details view.
- One notice line under the card (newest only). Links become chip buttons.
- Recently received files (M5, last ~5): between the notice line and the footer, replacing the
  "File transfers" row while it has items; drag out, click = Show in Finder.
- With 2+ devices the device list sits above the card; the selected row has a chip fill + 2 pt
  filament bar.
- States: Wi‑Fi; Bluetooth-only (same layout, hidden tiles are absent, not greyed); nothing
  connected (Nearby + "Keep both devices on the same Wi‑Fi"); attention (recovery cards first, one
  primary button each); onboarding (welcome + Settings / Quit).
- Verification card: monospaced 32 pt code, "Codes Match" primary, "They're Different" chip, Esc.
- Panel and notch share the content model (band, player, tiles, notice, words, symbols); the panel
  stays the only full entry point (onboarding, verification, recovery, Nearby, device list, routing,
  transfers, Quit), always has the header, never presents one device as "main".

```
+------------------------------------------+
| Bridgey                    ● Connected   |
| +--------------------------------------+ |
| | [ph] Galaxy S23                    > | |
| |      Wi-Fi · secure · 78 %           | |
| |--------------------------------------| |
| | [art] Nightcall        |<<  ||  >>|  | |
| |       Kavinsky · Spotify             | |
| |--------------------------------------| |
| | [Clipbd] [Send…] [ Ring ] [ Link ]   | |
| | [Screen] [ Call ] [ Ping ]           | |
| +--------------------------------------+ |
| Copied to Galaxy S23 · just now          |
|------------------------------------------|
| Settings…   Pair New Phone…   Quit Bridgey|
+------------------------------------------+
```

### 4.3 Windows in Ink

- **Settings (M3)**: native tabbed window, ⌘, (also from the panel), single instance, last tab
  remembered: General (launch at login, receive folder, photo sync, tel: handler, shortcuts, Notch
  island (beta), Show music in notch), Devices (paired devices, per-device overrides, Forget with
  confirmation), Features (global toggles), Privacy (notification mirroring, telemetry, clipboard).
  Every existing control in exactly one tab.
- QR pairing window, file transfer window, call overlay, screen-share chrome, onboarding: Ink tokens,
  no layout change.

### 4.3a Settings on both platforms (ux-designer review, 2026-11-20)

Decisions: five sections on both platforms, same names and order: **General, Devices, Features,
Privacy, Labs** (Labs now). Mac Settings stays dark (Ink decision), system grouped Form inside,
no Ink tokens there. KVM is called **Control from Mac**. Diagnostics file: `Telun-Diagnostics.json`.

- **General.** Mac: This Mac (Name committed on Return / focus loss, Launch at login) · Files and
  photos (received folder, photo destination, synced folder hidden for "Photos only"; paths with
  "~", middle truncation, Choose… inside the row) · Phone links (shows "Telun opens phone links"
  when it already does) · Keyboard shortcuts · version as a footer. Android: This phone (Name) ·
  Telun notifications · Background reliability · Quick Settings tip · Turn off Telun last, under a
  divider.
- **Devices.** Mac: a list (≈200 pt) beside a detail Form (HStack, not NavigationSplitView), "Pair
  New Phone…" on top (disabled with a reason during identity recovery). Android: list screen with
  "Scan pairing code" on top → a device screen. Device detail: per-device switches with captions
  `Turned off in Features` / `Off on {name}` (secondary colour, part of the accessibility value) ·
  `Re-pair {name}…` (Android without …) · `Forget…` (Android `Forget`) last. No raw device ID.
- **Features.** Intro: `Turn a feature off here to turn it off with every paired device. To turn it
  off with one device, use Devices.` One switch per feature with a one-line subtitle; options right
  under it: Notifications (permission, apps, actions), Calls (call apps / call controls), Media,
  Files (Mac: other Macs), Photos (Android: existing library). Android: notification apps on their
  own screen with search and Allowed / Not allowed groups, app name only.
- **Privacy.** Mac: notification history switch + Show History… (a sheet) + Clear. Both:
  Diagnostics; note `Telun connects your devices directly, over your local network or Bluetooth.
  Nothing goes through a server.` No "Test BLE Link" in release builds.
- **Labs** (each item "Beta"). Mac: Notch island · Remote Screen Share · KVM Input. Android: Remote
  Start · Pocket Mode (+ automatic detection) · Control from Mac (+ accessibility service) · later
  the camera ring.
- **Forget** (both): title `Forget “{name}”?`, message `This Mac stops connecting to {name} and
  deletes its settings. {name} keeps listing this Mac until you forget it there too. To use them
  together again, pair them again.` (Android: "This phone" / "this phone"); buttons Forget
  (destructive) and Cancel (default; Return never forgets). Android: Snackbar `{name} forgotten`.
- Mac window: no minimize button, no extra padding around the Form.
- Open: whether "encrypted in transit" is accurate (security-reviewer, only if asked).

### 4.4 Mac integration (behaviour, from the brief; not the look)

| Item | State / place in the order |
|---|---|
| M1 receive like AirDrop: notification (Show in Finder / Open) instead of Finder, quarantine, Where from | wired, uncommitted; needs tests + security-reviewer (device name in Where from) |
| M2 device name in mirrored notifications (2+ devices), Services "… with Bridgey", call names the phone | after the panel |
| M5 drop into / drag out of the panel | with the panel (shares N4's drop rules) |
| M7 Xcode project + Share Extension (click a device = send, nothing preselected) | last; signing / App Group need the user; security-reviewer |

## 5. Android

### 5.1 Theme

`InkTheme.kt`: one Material 3 dark scheme built from the tokens, replacing `BridgeyPurple*`
(`MainActivity.kt:85-101`) and the ad-hoc green dots (`MainActivity.kt:1523`, `:1875`). Always dark,
no dynamic colour (v2 proposed Material You; decision 1 overrides it). Mapping: background/surface =
paper, surfaceContainer = panel, secondaryContainer = chip, outlineVariant = line, onSurface = ink,
onSurfaceVariant = muted, primary = filament with onPrimary = paper, error = Material dark error.
Status bar and navigation bar dark.

Every role today's screens use must be mapped, or the M3 dark default (purple) leaks through:

| M3 role | Ink |
|---|---|
| background, surface, surfaceDim/Bright, surfaceContainerLowest | paper |
| surfaceContainerLow, surfaceContainer, surfaceContainerHigh/Highest, surfaceVariant, primaryContainer, tertiaryContainer | panel |
| secondaryContainer | chip |
| onSurface, onBackground, onPrimaryContainer, onSecondaryContainer, onTertiaryContainer | ink |
| onSurfaceVariant, outline | muted |
| outlineVariant | line |
| primary, secondary, tertiary | filament (on* = paper) |
| inverseSurface / inverseOnSurface | ink / paper |
| error / errorContainer | Material dark error / its container |
| surfaceTint | transparent (elevation adds no tint) |

`ConnectedDeviceCard` (`MainActivity.kt:1507`, `:1517`) uses `primaryContainer` for the card and
`primary` for the device tile: the card becomes panel, the tile a chip square with a Material
`laptop_mac` icon. A selected FilterChip (chip fill ≈ 1.14:1 on panel) keeps its check icon.

Clean-up: the "⌘" text as the Mac icon (`:1518`), "▣" (`:1541`) and 🧠 (`:1556`) become Material
icons; the green dots (`:1523`, `:1875`) become the status dot; "Turn off Bridgey" (`:1410`) is
reversible, so it is an Ink outlined button, not error red.

### 5.2 App screens

Today: one screen (`BridgeyApp`, `MainActivity.kt:485`) whose top bar toggles Settings
("Settings" / "Done"), and the QR screen that replaces it.

Plan: **Home keeps all of today's content** (`DeviceScreen`, `MainActivity.kt:1156-1419`); only the
island (5.4) is reduced. Home is restyled and ordered like the Mac panel:
- Header "Bridgey" + status dot + words.
- Attention and recovery cards first (`:1214-1230`, `:1320-1328`).
- With 2+ Macs a chip row switches Macs (one Mac = no chips); routing rows under the card
  (`:1262-1282`).
- Mac card: chip-square icon, name, **one** status line ("Wi‑Fi · secure · 84 %" / "Bluetooth
  only"), details behind a tap (transport detail, telemetry `:1515`).
- Quick actions from `deviceState.commands` (not a fixed four), the same order and labels as the Mac.
- Received links from every Mac (`:1232`, MD-7), `QuickActionsCard` (`:1287`), Screen sharing and
  Pocket Mode (`:1289-1310`), recent transfers with cancel / retry (`:1330-1347`).
- Nearby + "Scan pairing code" (`:1314-1319`, `:1349-1355`).
- Only missing permissions on Home (Allow / Enable cards); one notice line.

**Settings**: its own screen with a top app bar and a back arrow, and a `BackHandler` (M4.3),
replacing today's "Settings / Done" toggle (`:551-552`). Holds: Forget with its confirmation (it
already confirms on Home, `:1416`; it moves here, M4.2), the "Manage" state of the service cards
(`:1357-1400`), "Turn off Bridgey", feature titles and descriptions identical to the Mac (M4.4),
"Camera ring (beta)".

**QR pairing screen**: Ink, no flow change. No "Activity" destination (decision 13).

### 5.3 System surfaces in Ink

Ongoing notification of `BridgeyConnectionService` (the Mac name + one useful action), QS tiles
(clipboard, Books handoff), transfer notifications, share sheet target. Live Updates (API 36,
Samsung Now Bar) and CompanionDeviceManager are later spikes, not part of the reskin.

### 5.4 Camera ring + island (M8) — opt-in, default off

From `v3-notch/android.html`, corrected by the brief:
- **Signals around the punch-hole camera**: connect = a line runs once round the ring and fades;
  transfer = an arc shows progress, starting at the top, clockwise; done = the ring closes and
  pulses twice; clipboard = the whole ring blinks twice; call or ring from the Mac = the ring
  blinks (brief); pending (link, book, file to open) = a dot runs round and stays top-right until
  the ring is opened, **static** (decision 13). Nothing moves at rest.
- **Tap the ring** → it fills black into a 30 dp disc concentric with the camera, widens, and about
  110 ms later grows down into a card (≈ 320 dp); the camera stays in the card's top band, as the
  notch does on the Mac. Same path back; the ring runs once on close.
- **Island content**: top band = the Mac selected on Home + its battery (with 2+ Macs: chips, or
  "following Home: <Mac>"); one live item (transfer → pending → music); four actions labelled
  Clipboard, Send files, Link to Mac, Ring Mac (accessible names "Send clipboard to <Mac>" etc.).
  Closes on tap outside, Back, or the ring.
- **Touch and TalkBack**: the ring (≈ 34 dp) gets a 48 dp hit area; every ring signal also reaches
  the user through the existing notification; whether TalkBack sees a
  `TYPE_ACCESSIBILITY_OVERLAY` window is checked in the spike.
- Springs per axis like the Mac; content blurs and grows from 94 %. Reduce Motion
  (`ANIMATOR_DURATION_SCALE == 0`): static states, no pulse, no breathing (the prototype's 1 ms strobe
  bug is not ported).
- **Implementation**: `TYPE_ACCESSIBILITY_OVERLAY` window owned by the existing
  `BridgeyAccessibilityService` (a normal overlay sits under the status bar and can't take the tap),
  positioned from `DisplayCutout` bounding rects; touch passes through everywhere except the ring /
  island; must not break KVM injection in the same service. Inactive with no cutout, in rotation,
  on the lock screen / AOD / full screen (the system notification takes over). No new permissions.
  If the accessibility service is off, the switch explains and links to the system setting.
  Without it, the island opens from the ongoing notification or a QS tile.
- Risk: Google Play policy on accessibility use (not an issue outside Play). S23 spike: cutout
  position, One UI with an overlay in the status bar, pulling down the shade.

#### 5.4a Rolled back: selected-text pill (2026-11-22)

- **Why it was tried.** Browsers on the phone (Brave, Chrome, Firefox) never start a system drag
  for selected text, so dropping text on the camera works only in apps such as Samsung Notes.
  The idea: while text is selected, the pill grows into "Send · <Mac>" and one tap sends it.
- **Design.** ux-designer, 2026-11-22: Labs, off by default; shown 0.7 s after the selection
  settles, at least 3 characters, never in password fields, only while the chosen Mac is
  connected; text read only at tap time. Mockups: claude.ai/artifact/8GRM7wToUTSyKoUUYWXG9U.
- **Decision (user, 2026-11-22).** Not worth it: rolled back before any hardware test. Selected
  text goes to the Mac only through the system menu (Share ▸ Telun, or ⋮ ▸ Send to Mac).
- **The code**, should it be revisited: `docs/rollbacks/2026-11-22-selection-pill.patch`
  (applies to `a67985a`). It turned on selection events for the ring's accessibility service
  only while the setting was on, without window-content access; whether browsers report
  selections that way was never checked. Widening the service to window content would need
  security-reviewer first.

## 6. Order

| # | Step | Platform | Estimate |
|---|---|---|---|
| 0 | M1 tests + security-reviewer, commit | Mac | ½ day |
| 1 | Ink theme files, `ProductName`, dark forced on windows | both | ½–1 day |
| 2 | N0 notch spike | Mac | 1–2 days |
| 3 | Menu bar panel in Ink (4.2) + N1 overview (shared band/tiles) | Mac | 2 days |
| 4 | N2 transients, N3 calls | Mac | 2 days |
| 5 | Android theme + Home / Settings (5.1, 5.2, M4) | Android | 1½–2 days |
| 6 | Settings in tabs (M3), other Mac windows | Mac | 1½ days |
| 7 | N4 drop + M5 panel drag & drop, N5 media | Mac | 1½ days |
| 8 | Android system surfaces (5.3) | Android | 1 day |
| 9 | Camera ring spike, then ring + island (5.4) | Android | 3–4 days |
| 10 | M2, then M7 (needs signing decisions) | Mac | later |

Each step: green build, existing tests pass, unit tests for new pure logic (geometry, priority,
token mapping, tab mapping), a short HW smoke test (notched MacBook + S23; TCP and Bluetooth-only
peer), one commit with the user's OK. code-reviewer after N0, N3, step 5 and step 9 (on request).

## 7. Open questions

None blocking. To check in spikes: TalkBack and touch-through of the accessibility overlay on the
S23 (step 9); window level vs. menu bar, Spaces and full screen (N0).
