# 1 · Understanding Telun (from the Bridgey repository)

*Sources: README.md, ARCHITECTURE.md, ui/README.md, features/*, docs/QR_PAIRING_V1.md,
agent-knowledge/ux-designer/*, the earlier "Quiet Bridge" study (`design-study/`),
macOS `BridgeyApp.swift`, Android `MainActivity.kt`, `BridgeySettings.kt`. Read on
2026-11-06 at `feature/multi-device` 253593b.*

## What it is today

A local-first, peer-to-peer link between Android phones and Macs:
- Devices are discovered over Bonjour/mDNS, connected over TCP and encrypted with AES-GCM.
- Trust is explicit: a pinned signing identity, and pairing with a six-digit code today. QR pairing v1 is specified but not yet implemented.
- Every installation is an equal peer. One phone can pair with several Macs and vice versa.

| Area | State | Notes |
|---|---|---|
| Multi-device core | stable | Per-peer sessions; directory; selection (UI-only); `preferredDeviceID` routes "legacy" single-peer features (calls, media, screen) |
| Notifications | stable | Synchronised as **state** (Clear All on phone clears Mac); actions/replies where Android exposes them |
| Media continuity | stable | Phone media in the Mac panel; media keys control the phone. Needs **Input Monitoring + Accessibility**; results are truthful ("confirmed / no answer / not applied") |
| Calls | stable | Answer/Decline/Hang up on Mac; dial from selection, clipboard or `tel:` |
| Files / photos | stable | Streaming with progress, cancel, retry; Finder Services "Send to …"; photo sync to a folder or Photos |
| Clipboard, links, Books handoff | stable / alpha | Sent on demand, never automatically |
| Device status | stable | Battery, storage, RAM, CPU, temperature; sampled only while visible |
| Find / Ping | stable | |
| BLE fallback | experimental, debug-only | Authenticated separately; media only |
| Screen share / KVM / touchpad / Pocket mode | experimental | Phone as touchpad + keyboard; view-only mirroring; gesture work in progress |
| Diagnostics | stable | Bounded, content-free export |

**Native API inventory (grep, 2026-11-06):**
- **macOS** uses `MenuBarExtra`, `SMAppService` (login item), `UNNotificationCategory/Action` and a custom `NSWindow` for Settings.
- **Not used on macOS:** `MPNowPlayingInfoCenter`/`MPRemoteCommandCenter`, App Intents, WidgetKit, status-item drag and drop, `NSProgress` file publishing, a Share extension.
- **Android** uses foreground services (`connectedDevice`, `mediaProjection`, `dataSync`), `TileService` and `MediaSession`.
- **Not used on Android:** CompanionDeviceManager, Live Update / ProgressStyle notifications, Direct Share shortcuts. The app depends on Material3 1.3.1 and has no Navigation library.

## What Telun already does well
- **Truthful status.** "Connected" means an authenticated session exists; command results are honest. This is rare and valuable; keep it as a brand promise.
- **Peers, not a master.** The architecture already treats devices as equals.
- **Privacy by construction.** No accounts, no cloud, content-free diagnostics. This is the brand's backbone.
- **Notifications as state**, not a stream of copies. Better than most competitors.
- **Breadth.** Calls, media, files, photos, clipboard, find: the full "phone present on Mac" set exists.

## What feels experimental
BLE fallback; KVM/touchpad/gestures; screen share; Pocket mode; Books handoff;
the BLE "Test link" button in Settings; CPU/memory telemetry; Ping as a separate
action from Ring.

## What feels unlike a polished commercial product
(Details and file references are in `design-study/boards/01-audit.html`.)
- "Forget" acts immediately with no confirmation, on both platforms (P0).
- Architecture leaks into copy: "Files, media, calls, links and screen share currently use X".
- Two-sided feature consent (16 toggles on each side) is invisible until something fails. The same transfer error is repeated with a Retry that cannot succeed.
- The panel is one long vertical stack with no hierarchy; the Mac app has no keyboard shortcuts; telemetry uses emoji.
- Settings is one long form in a custom window with no ⌘,.
- Android is a single screen that toggles "Settings/Done", with no navigation.
- Three different visual identities (navy icon, purple Android, Mac system accent).
- Media keys need two of the most alarming macOS permissions (Input Monitoring, Accessibility).

## Keep
- The truthful-status model.
- Peer model.
- Local-first privacy.
- Notifications as state.
- Command result reporting.
- QR pairing spec.
- The "link line" state language from the Quiet Bridge study (solid / flowing / dashed / broken). It becomes Telun's symbol.

## Remove (from primary surfaces)
- Emoji telemetry.
- CPU and memory in the main surface (they belong in device details, if anywhere).
- Ping as a separate action (fold it into Ring).
- "Quit" as a primary button.
- The BLE test button.
- "Turn off" on the Android home screen.
- The legacy-routing sentence.
- The per-side double toggles as the way users understand features.

## Redesign completely
- The Mac menu bar experience.
- Settings, which becomes a native scene.
- Pairing, which becomes a QR window plus an approval step.
- Media, which moves into macOS Now Playing.
- Android navigation and system surfaces.
- Error and recovery copy.

## Core Telun identity
1. **Presence:** you can always tell, at a glance, whether your phone is "here".
2. **Native surfaces:** Telun shows things where macOS and Android already show them.
3. **Equal peers.**
4. **Nothing leaves your network.**
