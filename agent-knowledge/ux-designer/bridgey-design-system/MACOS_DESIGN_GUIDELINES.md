# macOS design guidelines

Target: macOS 13+, SwiftUI with AppKit where needed. Sources: Apple HIG pages in `../SOURCE_REGISTER.md`
(read 2026-11-01). Each rule says where it comes from.

## 1. What a Mac user expects (HIG Designing for macOS)
- Several apps open at once; smooth active/inactive transitions.
- Keyboard and pointer first; standard shortcuts work; menus list commands.
- Windows can be moved, resized and hidden; nothing critical at a window's bottom edge (HIG Layout).
- Settings in a Settings window opened with ⌘, (HIG Settings).

## 2. Menu bar extra and the panel
HIG (The menu bar): a menu bar extra uses a symbol or template icon the system tints; **display a menu,
not a popover, unless the functionality is too complex for a menu**; don't rely on the extra being
visible (the system can hide it); expose functionality elsewhere too; let people decide whether the extra
is shown.

Bridgey decision (current, keep): the `.window`-style panel is justified because it shows live,
interactive content (device list, media controls with artwork and progress, telemetry, verification
prompts) that a menu cannot. Constraints that follow from the HIG guidance:
- The panel is **glanceable and transient**: status and the most frequent actions only.
- **No destructive or multi-step actions in the panel** (Forget, pairing settings, permissions). They
  live in Settings; the panel links there ("Manage in Settings…").
- **No information only in the panel**: anything important (incoming call, verification request,
  failure) must also reach the user when the panel is closed (notification or the app's window).
- Because the extra can be hidden, provide another way in: the Settings window and the app's menu.
  Showing the extra should be a user setting (open decision: it is always shown today).
- Width 340 pt; content must fit without horizontal scrolling at the default text size.
- Menu bar symbol: SF Symbol template; changes must remain legible at 24 pt bar height and never rely on
  colour.

## 3. Settings window
HIG (Settings, macOS): a toolbar with panes, title reflects the pane ("Bridgey Settings" if single pane),
dim minimize/zoom, restore the last pane, opened from the app menu and ⌘,; don't duplicate system-wide
settings (appearance, accessibility).

Bridgey target structure (proposal; today it is one long form):
| Pane | Contents |
|---|---|
| General | launch at login, menu bar options, notifications from Bridgey |
| Devices | paired devices list: icon, name, status line (Connected / Connected over Bluetooth / Last seen …); select a device to see its features and **Forget…** |
| Features | global feature switches, with what each sends where |
| Advanced | diagnostics export, experimental flags (debug) |

Interim step if panes are too large a change: move "Paired devices" to the top of the form and make
Forget visible per row (not inside a disclosure).

## 4. Windows, sheets, popovers, panels
- Use system windows only; no custom frames (HIG Windows).
- Sheets for short, modal tasks tied to a window (device details, confirmations); one sheet at a time;
  reasonable default size (HIG Sheets).
- Popovers for small transient content near the control that opened it; never a cascade (HIG Popovers).
- Screen share is a regular resizable window.

## 5. Alerts and confirmations (HIG Alerts)
- Use alerts for uncommon, destructive actions that can't be undone, and for actionable errors; not for
  information.
- Title names the action and object: **"Forget “Pixel 8”?"**. Message states the consequence in one or
  two sentences. Button titled with the verb (**"Forget"**), never "OK".
- Always include **Cancel**. **Do not make Cancel the default button**; if you want people to read the
  alert rather than press Return, make **no** button the default.
- Destructive *style* is for destructive actions the user did not deliberately choose. Forget is
  deliberately chosen, so the HIG does not require the destructive style on its confirm button; Bridgey
  uses `role: .destructive` anyway only if the action is offered from a place where it could be hit by
  accident (decide per case and be consistent).
- Use the caution symbol sparingly.

## 6. Notifications (HIG Notifications)
- Concise, one notification per event, no repeats for the same thing; errors use alerts, not notifications.
- Provide text that still makes sense when previews are hidden ("Call from your phone" rather than the
  number when previews are off).
- Mirrored Android notifications: show the source device name; keep actions to the ones Android exposes.

## 7. Permissions on the Mac (HIG Privacy)
- Ask only when the user starts the feature that needs it; explain why in the purpose string and in the
  UI before the system prompt.
- For permissions granted in System Settings (Accessibility, Input Monitoring, Screen Recording, Local
  Network), show a clear state ("Needs permission") with a button that opens the right pane, and detect
  when it is granted without a restart where the API allows.
- Never imply that Bridgey sends data to a server.

## 8. Keyboard (HIG Keyboards, Accessibility)
- Don't repurpose standard shortcuts. ⌘, Settings; Esc cancels; Return triggers the default button only
  where one is appropriate.
- Every control reachable with Full Keyboard Access. Lists support arrow keys.
- The global hot key (`GlobalHotKey.swift`) must be user-configurable and not collide with system shortcuts.

## 9. Writing (HIG Writing)
Action verbs on buttons; title case for buttons and menu items ("Forget Device…", "Pair Again"); an
ellipsis when more input follows; consistent sentence case for descriptions. Use the glossary terms.
