# Implementation brief: Bridgey native macOS integration + notch + Android camera ring

You are implementing a package of UX work for **Bridgey**, an open-source, local-first bridge
between Android and macOS (repo: `/Users/tomaszach/projekty/bridgey-MAC-android`).
Read `CLAUDE.md` in the repo first and follow it. Report to the user **in Czech**; code,
comments and commit messages stay in English.

The product's provisional new name is "Telun". **Do not rename anything to Telun** — not code
identifiers, not bundle IDs, not user-visible strings. Every user-visible product name stays
"Bridgey" in this package, but route it through a single constant (e.g. `ProductName.display`)
wherever you add or touch such a string, so a later rename is a one-line change.

---

## 0. Ground rules

### Where you work
The main working tree has uncommitted security work (record layer v2, P1). **Do not touch it.**
Work in a separate worktree based on the committed HEAD of `feature/multi-device`
(not `main` — `main` is 8 commits behind and lacks the F12–F15 security hotfix):

```sh
cd /Users/tomaszach/projekty/bridgey-MAC-android
git worktree add ../bridgey-mac-integration -b feature/mac-integration-p1 feature/multi-device
cd ../bridgey-mac-integration
```

- Commit to `feature/mac-integration-p1`, **one commit per milestone (or sub-step)**, never push,
  never merge, never touch other branches. End commit messages with the attribution lines your
  harness gives you.
- The design references live **untracked in the main tree**, so they are not in your worktree.
  Read them by absolute path (see §6). Don't copy them into the branch.

### Build & test
```sh
# macOS — Package.swift is at the repo root
swift build && swift test                 # from the worktree root
cd macos && ./build-app.sh                # -> macos/.build/debug/Bridgey.app

# Android
export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
cd android && ./gradlew :app:testDebugUnitTest :app:assembleDebug
```
- Features live in `features/<name>/{android,macos,tests/...}`; a new feature folder must be
  registered in BOTH `let features` (Package.swift) and `val features` (android/app/build.gradle.kts).
- **Do not** overwrite `/Applications/Bridgey.app`, do not kill the running Bridgey, do not
  `adb install` — the user does device testing. (Note for the user's test notes: `adb install -r`
  on the S23 silently disables Bridgey's accessibility service; re-enable it manually.)
- The `delegate_to_coworker` local AI is unavailable — read the repo directly.
- Every milestone must leave the build green and existing tests passing. Add unit tests for any
  pure logic you introduce (state priority, naming, xattr/quarantine metadata building, etc.).

### Specialist agents (per CLAUDE.md, use judgment)
- **security-reviewer**: mandatory for M1 (quarantine + Where-from metadata) and M7
  (Share Extension → app IPC). Fix what it finds before committing.
- **code-reviewer**: after M3, M5, M6, M7.
- **qa-engineer**: once at the end, to produce the device test plan (§8).
- **ux-designer**: only if you must deviate from the designs below.

### Visual direction
**Dark "Ink" only.** The prototypes contain an Ink theme and a Sci-fi theme; implement Ink and
ignore Sci-fi entirely (no theme switch). Native system materials and SF Symbols on macOS,
Material 3 on Android. No emoji in UI.

### Order
Small, testable work first; big work after, each big feature **behind an opt-in setting that
defaults to off**. If a milestone gets blocked (signing, entitlements, an API that doesn't
behave as assumed), commit what works, write down why it's blocked, and move on to the next
milestone. Don't hack around a platform limitation.

---

## M1 — Receive files like AirDrop (macOS)  ⟵ highest value, do first

Today, every received file opens Finder and steals focus
(`NSWorkspace.shared.activateFileViewerSelecting([destination])` in the file-receive path of
`macos/Sources/BridgeyMac/Pairing.swift`, guarded by `syncAsset == nil`; a second call around the
receive-directory helper also exists). Received files carry no quarantine attribute.

1. **Stop opening Finder** on receive. Instead, post a local notification:
   title "<file name>" (or "3 files" for a batch), body "From <device name>", actions
   **Show in Finder** (reveals the file) and **Open** (opens with the default app). Tapping the
   notification body = Show in Finder. Use a dedicated `UNNotificationCategory`. Keep the existing
   explicit "open receive folder" user action working (that one may still open Finder — it's
   user-initiated).
2. **Quarantine**: set `com.apple.quarantine` on every received file via
   `URLResourceValues.quarantineProperties` (`kLSQuarantineAgentNameKey` = "Bridgey",
   `kLSQuarantineTypeKey` = `kLSQuarantineTypeOtherDownload`). This applies to synced
   photos/videos too. This is a security fix: a received `.app` or script must hit Gatekeeper.
3. **Where from**: write `com.apple.metadata:kMDItemWhereFroms` (binary plist array of strings)
   so Finder's Get Info shows the origin. Content: a single string like
   "Bridgey — <device display name>". No IPs, no IDs, no paths. Ask security-reviewer whether
   the device name should be there at all (the xattr travels with copies); follow its verdict.
4. **Progress on the file icon**: while a file is being written, publish an `NSProgress`
   (`Progress(totalUnitCount:)` with `fileURL`, `kind = .file`, `fileOperationKind = .receiving`
   or `.downloading`, `publish()`/`unpublish()`) so Finder shows the progress bar on the icon.
   If the current write path writes to a temp location and moves at the end, publish on the
   final URL only if Finder actually shows it; otherwise document it and skip this sub-item.

Tests: unit-test the metadata builders (quarantine dictionary, WhereFroms plist encoding,
notification content for 1 vs N files).

## M2 — Notification identity + Services naming (macOS)

1. **Mirrored Android notifications** must say which phone they came from. In
   `postNotification(_:deviceID:)` (Pairing.swift) the title is the app name and the subtitle
   is the sender/conversation title. When more than one paired device mirrors notifications,
   make the title "WhatsApp · Galaxy S23" (app · device display name); with a single device,
   keep it as today. The existing `threadIdentifier` (per Android logical identity, i.e. per
   conversation, already scoped by deviceID) is intentional: keep it. Don't break the existing
   reply/dismiss actions, sounds, or the reconciliation / Clear All logic.
2. **Services** (`macos/Resources/Info.plist` `NSServices`, handlers in `BridgeyServices.swift`):
   - rename "Send to Bridgey…" → **"Send with Bridgey…"** (keep "Call with Bridgey");
   - add **"Open Link with Bridgey"** for `public.url` / plain-text URLs → sends the link to the
     phone through the existing links/web-handoff path (feature key `links`);
   - when "Call with Bridgey" (or the tel: handler) runs, the confirmation/call UI must name the
     device the call will be placed on ("Call +420… on Galaxy S23?"). With several connected
     devices, let the user choose; never silently pick one.
   After changing Info.plist, note in the test plan that `/System/Library/CoreServices/pbs -update`
   (or logout) may be needed for Finder to pick up the new names.

## M3 — Settings in tabs, opened with ⌘, (macOS)

The Settings window is currently a hand-made `NSWindow` hosting one long `Form`
(`BridgeyApp.swift`, around line 709 and the `SettingsView` below it).
- Restructure into a native tabbed settings window (toolbar-style tabs, like System apps):
  **General** (launch at login, receive folder, photo sync destination, tel: handler, shortcuts),
  **Devices** (paired devices, per-device feature overrides, Forget), **Features** (global
  feature toggles), **Privacy** (notification mirroring, telemetry, clipboard).
  Map every existing control to exactly one tab; don't drop any.
- Window title follows the selected tab; window remembers last tab and position.
- **⌘,** opens it whenever Bridgey is active (the app is `LSUIElement`, so also add a
  "Settings…" item with ⌘, in the panel and make sure the shortcut works while the panel is key).
- Single instance: opening again focuses the existing window.
- Keep the global × per-device feature model exactly as is
  (`effectiveFeatureEnabled = global && device != false`).

## M4 — Settings fixes on both platforms

1. **Forget confirmation** (macOS and Android): Forget asks first — destructive alert/dialog
   "Forget <device>?" / "You'll need to pair again to use it." / [Cancel] [Forget]. Cancel is
   the default. macOS: the Forget button in Settings › Devices. Android: Settings screen in
   `MainActivity.kt`.
2. **Remove Forget from the Android home screen** (the device card on the main screen has a
   direct Forget with no confirmation). Forget lives only in Settings.
3. **Android system Back** in Settings returns to the home screen instead of closing the app
   (`showingSettings` in `MainActivity.kt` has no `BackHandler`).
4. **Unified texts and defaults**: make `BridgeyFeature` titles and descriptions identical on
   macOS (`BridgeySettings.swift`) and Android (`BridgeySettings.kt`), wording from the Mac side
   unless the Android one is clearer (e.g. "Calls from Mac" vs Android wording — pick one per
   key, plain words). Defaults: today the Mac turns `media` and `photoSync` off while Android
   only turns off opt-in features. Unify to "only opt-in features default off". If a Mac default
   is off because it needs a new OS permission, keep it off and say why in the report. Changing
   a default must not flip the value for existing users who already have a stored value —
   defaults only apply when nothing is stored. Android-only `KVM_INPUT` stays Android-only.

## M5 — Drag & drop in the panel (macOS)

- Dropping files onto the open menu-bar panel sends them to the routed/selected device
  (show a clear drop-target state naming the device; reject with an explanation if the device
  can't receive files, e.g. BLE-only link — files need Wi-Fi/TCP).
- Recently received files appear in the panel (last ~5, from this session is fine) and can be
  **dragged out** to Finder/other apps (`NSItemProvider` with the file URL) and clicked to
  Show in Finder.
- Not in scope: dropping onto the menu-bar icon itself.

## M6 — Mac notch island (big, opt-in, default off)

Design: `/Users/tomaszach/projekty/bridgey-MAC-android/design/telun-brand-study/v3-notch/index.html`
(open it in a browser and read the source; use only the Ink theme).

Core idea: content grows **out of the notch at notch level** — one black shape continuous with
the hardware notch, concave top fillets where it meets the screen edge. Nothing may look like a
window opened below the notch. Transitions are spring animations per axis (prototype values:
width k300/c26, height k260/c27, corner radius k300/c30); content crossfades with a slight blur
and scale .94→1.

- Implementation: a borderless, non-activating `NSPanel` at the top centre of the built-in
  display, above the menu bar, positioned from `NSScreen.auxiliaryTopLeftArea` /
  `auxiliaryTopRightArea` / `safeAreaInsets`; joins all Spaces, ignores mouse outside the shape;
  one `Shape`/path for the outline animated with springs. On a screen without a notch
  (external display, older Mac) the feature is inactive and the existing UI is used.
- States to implement (with this priority, highest first — the prototype had this wrong):
  **incoming call (ringing)** > **active call** > **file drop target** > transient
  (**clipboard arrived**, **file transfer progress/sent**) > **media now playing** > idle.
  A drag must never replace a ringing call. Transients never hide an active call; they queue or
  show as a compact badge.
- Incoming call: caller + device, **Accept** and **Decline** far apart (not adjacent), Decline
  on the left, clear colours; also reachable by keyboard and VoiceOver.
- Click on the notch → **expanded overview**: connected device(s) with battery, and quick
  actions (Send clipboard, Send files, Ring phone, Open panel). Click outside/Esc collapses.
- Hover → subtle growth hint only. Respect Reduce Motion (cross-fade, no springs) and
  Increase Contrast.
- Setting: General › "Notch island (beta)", default **off**. When off, behaviour is exactly as
  today (existing `CallOverlayWindow` etc.). When on, the notch replaces the call overlay on the
  built-in display; other UI is unchanged.
- Keep battery in mind: no timers/animation when idle.

## M7 — Xcode project + Share Extension (big)

Goal: Bridgey appears in the system **Share** menu (Finder right-click › Share, share sheets in
any app). Today the build is SwiftPM-only (`macos/build-app.sh` assembles the bundle), which
can't produce an `.appex`.

- Add the minimum build infrastructure needed to produce and embed a Share Extension
  (`Contents/PlugIns/*.appex`), signed with the same identity `build-app.sh` already picks
  ("Apple Development", Team ID YLZAY7AFSU). Preferred: keep SwiftPM as the source of truth for
  the app and tests and add an Xcode project (or XcodeGen spec, if available) only for the
  extension + embedding; `build-app.sh` must still produce a working app. Explain your choice.
- Extension UI (native share sheet style): list of paired devices, **nothing preselected**;
  **clicking a device sends** (no extra Send button); devices that can't receive files right now
  are shown disabled with the reason ("Bluetooth only — needs Wi-Fi"). Accepts files and URLs
  (URLs go through the links path).
- IPC extension → app: pick the simplest robust option (App Group container + Darwin
  notification, or XPC). The main app must validate everything it receives; there must be **no
  UI-less send path** that any other process on the Mac could trigger (no unauthenticated URL
  scheme that sends files). This needs security-reviewer approval before commit.
- If the extension needs entitlements or signing the user must set up (App Group, provisioning,
  Developer ID), **stop and ask the user** with an exact list of what's needed and why — don't
  ship ad-hoc workarounds.
- Out of scope here: App Intents/Shortcuts, Action Extension, widget, Focus filters.

## M8 — Android camera-ring notifications + island (big, opt-in, default off)

Design: `/Users/tomaszach/projekty/bridgey-MAC-android/design/telun-brand-study/v3-notch/android.html`
(Ink theme only; read the feasibility table at the bottom).

- Signals are drawn **around the punch-hole camera**: a thin ring draws itself for an incoming
  Bridgey event (clipboard from Mac, file received), an **arc shows transfer progress**, a blink
  for a Mac-side call/ring, and a small **pending dot** for an unseen event.
- **Tap the ring** → it springs/morphs into an island (≈320dp wide) with 4 quick actions:
  **Clipboard → Mac**, **Send files**, **Link to Mac**, **Ring Mac**. Tap outside / Back closes.
- Implementation: a `TYPE_ACCESSIBILITY_OVERLAY` window owned by the existing
  `BridgeyAccessibilityService` (a normal app overlay sits under the status bar and can't
  receive the tap), positioned from `DisplayCutout.boundingRects` / cutout path; touch-through
  everywhere except the ring/island. Rotation, no cutout, and cutout-less displays → feature
  inactive. Must not break KVM input injection, which the same service does.
- Reduce motion (`ANIMATOR_DURATION_SCALE == 0` / remove animations): no pulsing at all — static
  states. (The prototype had a bug that turned the breathing dot into a 1 ms strobe; don't port
  it. Also its rotate(225deg) start angle was wrong; the arc starts at the top, clockwise.)
- Setting: "Camera ring (beta)", default **off**, with an explanation that it needs the
  accessibility service already used for KVM. If the service is off, the toggle explains and
  links to the system setting.
- No new permissions beyond what the app already has.

---

## 6. References (absolute paths, main tree, read-only)
- Integration study (incl. UX review and phases): `/Users/tomaszach/projekty/bridgey-MAC-android/design/telun-brand-study/macos-integration/index.html`
- Mac notch prototype: `/Users/tomaszach/projekty/bridgey-MAC-android/design/telun-brand-study/v3-notch/index.html`
- Android ring prototype: `/Users/tomaszach/projekty/bridgey-MAC-android/design/telun-brand-study/v3-notch/android.html`

## 7. Explicitly out of scope
Universal/automatic clipboard sync; sensitive-clipboard filtering (separate decision); Finder
tags; Touch Bar; Dock tricks; menu-bar-icon drop; Control Center/ControlWidget; widgets; App
Intents; Focus filters; Liquid Glass restyling; the Sci-fi theme; any protocol, handshake,
crypto or pairing change; renaming to Telun.

## 8. Definition of done / final report (in Czech)
1. Per milestone: done / partial / blocked (why), commit hash, files touched.
2. `swift test` and `./gradlew :app:testDebugUnitTest` results (paste the summary lines).
3. A **device test checklist** (from qa-engineer, reviewed by you), per milestone, with concrete
   steps and expected results on the user's setup: MacBook with notch + Samsung S23 Ultra.
   Include: receiving 1 file / a batch / a `.app` (Gatekeeper must warn) / photo sync; two
   phones' notifications grouping; Services names in Finder; ⌘,; Forget cancel/confirm on both
   platforms; Android Back; drag in/out; notch states incl. ringing during a drag; camera ring
   with Reduce Motion on; Share from Finder with a BLE-only device.
4. Any decision you made that the user should confirm, and anything you saw that's wrong but
   left alone.
