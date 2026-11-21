# 4 · Technical feasibility

Classification: **Native / straightforward** · **Native but non-trivial** ·
**Custom implementation** · **Technically constrained** · **Conceptual / experimental**.
"Spike" = a 1–2 day experiment must confirm the assumption first.

| Concept | Class | Reasoning / risk | Spike? |
|---|---|---|---|
| Menu bar glyph + `MenuBarExtra(.window)` panel | Native / straightforward | Exists today; redesign only; template image for tinting | — |
| SwiftUI `Settings` scene (⌘,), pairing `Window`, confirmation sheets | Native / straightforward | Replaces custom `NSWindow` | — |
| Notifications grouped per phone; call as time-sensitive | Native / straightforward | `UNNotificationCategory` exists; add `threadIdentifier`, interruption level; time-sensitive needs the entitlement/user setting | — |
| Background operation (Mac) | Native / straightforward | `SMAppService` login item exists | — |
| Phone media in Now Playing + media keys | Native but non-trivial | macOS needs explicit `playbackState`; unclear whether a non-audio app can own Now Playing; stale-state reports | **Yes**, first |
| Drop file on the menu bar glyph | Native but non-trivial | Drag destination on status-item button/window; may need AppKit `NSStatusItem` instead of `MenuBarExtra` | Yes |
| Share extension | Native but non-trivial | New target, App Group to hand files to the main app | — |
| Finder progress via `NSProgress` publishing | Native but non-trivial | Background knowledge, not re-verified; sandbox file access | Yes |
| Control Center controls / App Intents | Native but non-trivial | macOS 26+; early adoption bugs reported | Later |
| Android navigation, share targets, QS tile, ongoing notification | Native / straightforward | Tile + FGS exist | — |
| Android CompanionDeviceManager association | Native but non-trivial | Docs frame presence around BT/BLE; LAN peer association unverified; use BLE link as anchor | **Yes** |
| Android Live Updates (ProgressStyle) | Native but non-trivial | API 36+; Samsung Now Bar mapping; fallback notification | — |
| Device discovery (Bonjour/NSD) | Native / straightforward | Exists | — |
| File transfer | Native / straightforward | Exists; resumable transfer on roadmap | — |
| QR pairing | Native but non-trivial | UI simple; protocol needs human cryptographic review (spec rev 3) | — |
| **Notch Presence island** | Custom implementation · Technically constrained | No public API; borderless non-activating `NSPanel` positioned from `safeAreaInsets`; full-screen Spaces, external displays, auto-hide menu bar, screen recording, VoiceOver need handling; some apps rely on private APIs (not acceptable) | **Yes**, Labs |
| Screen streaming | Technically constrained | Android MediaProjection consent per session; Wi-Fi bandwidth | — |
| KVM / touchpad | Technically constrained | Android accessibility service; security review; macOS input indicator required | — |
| Cross-device media hand-off ("move this song") | Conceptual / experimental | No cross-OS session-transfer support | — |

## Notch: implementation sketch (assumption, not verified)
- Create one `NSPanel`: `.nonactivatingPanel`, `.borderless`; level above the menu bar; `collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]`.
- Show it only on `NSScreen` instances whose `safeAreaInsets.top > 0` (the built-in display). Hide it when the frontmost app is full-screen, when the menu bar is hidden, and on every non-notched screen.
- Track hover with an `NSTrackingArea` around the camera housing's `auxiliaryTopLeftArea` / `auxiliaryTopRightArea` gap. Use a dwell of about 300 ms to avoid accidental opens.
- Make it accessible: an `NSAccessibility` element with a label; every event it shows is also posted as a notification, so VoiceOver users miss nothing.
- **No private APIs.** If public APIs can't deliver this reliably, cut the feature.
