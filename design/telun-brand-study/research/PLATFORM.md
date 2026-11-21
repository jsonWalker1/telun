# 3 · Platform research (Apple and Android)

Each item is split into **Finding** (what a source says), **Interpretation** (my design
reading) and **Feasibility** (assumption until spiked). Searches made 2026-11-06.

## macOS

### Liquid Glass (macOS 26 Tahoe)
- **Finding:**
  - Liquid Glass is Apple's design language across platforms, introduced at WWDC 2025.
  - Standard SwiftUI/AppKit components (toolbars, sidebars, the menu bar, window controls, `List`, `Form`) adopt it with little work; custom designs need more effort.
  - Apple's guidance: "avoid glass on glass". The HIG was updated in Sept 2025 [secondary sources: [dev.to](https://dev.to/diskcleankit/liquid-glass-in-swift-official-best-practices-for-ios-26-macos-tahoe-1coo), [ArcTouch](https://arctouch.com/blog/apple-liquid-glass)].
- **Interpretation:** every custom surface Telun draws will age; every standard one updates itself. This is the strongest argument for native controls.
- **Feasibility:** Native / straightforward (build with the current SDK, use standard components).

### Menu bar, Control Center
- **Finding:**
  - In macOS 26, third-party apps can provide **Control Center controls** that users can also pin to the menu bar.
  - Users manage which apps may show menu bar items in System Settings.
  - Reviewers report early adoption problems [[9to5Mac](https://9to5mac.com/2025/07/09/macos-tahoe-has-big-control-center-upgrades-heres-everything-new/), [MacStories](https://www.macstories.net/stories/macos-26-tahoe-the-macstories-review/3)].
- **Interpretation:** "Send Clipboard" and "Ring phone" are perfect one-tap controls; they don't need Telun's own UI at all.
- **Feasibility:** Native but non-trivial (macOS 26+ only; App Intents behind it; reported early bugs).

### Notch
- **Finding:**
  - `NSScreen.safeAreaInsets` (top inset > 0 on notched displays) and `auxiliaryTopLeftArea`/`auxiliaryTopRightArea` (macOS 12+) describe the unobscured areas beside the camera housing [[Apple docs](https://developer.apple.com/documentation/appkit/nsscreen/auxiliarytopleftarea-uglc.md)].
  - There is **no public API for UI "in" the notch**.
  - Third-party "notch" apps (NotchNook, boring.notch) draw borderless panels at the top centre. boring.notch's codebase includes private CGS "Space" calls [[community guide](https://skillsmp.com/creators/snowingfox/macos-island/codex-skills-island-best-practice)].
  - A developer reports that raising the window level alone does not make a window cover the notch area in full-screen apps [[Apple forums](https://developer.apple.com/forums/thread/716741)].
  - NotchNook also runs on non-notched displays as a "half-sized notch" [[Macworld](https://www.macworld.com/article/2406934/notfhnook-macbook-dynamic-island-widgets-files-tray.html)].
- **I did not find an official HIG statement about the notch.** Statements about "what Apple says about the notch" are therefore **not** made in this study.
- **Interpretation:** a notch surface is possible as an app-drawn window, not as a system feature. It must be optional, transient and degrade to the menu bar.
- **Feasibility:** Custom implementation; Technically constrained in full-screen Spaces and on external displays.

### Now Playing
- **Finding:**
  - On macOS, apps must set `MPNowPlayingInfoCenter.playbackState` explicitly; macOS cannot infer it from the audio session.
  - Remote commands go to the "now playing" app.
  - Reports differ on whether an app that plays no audio itself can hold that role.
  - There are forum reports of stale states [[Apple forums 799691](https://developer.apple.com/forums/thread/799691), [685333](https://developer.apple.com/forums/thread/685333)].
- **Interpretation:** if it works, the phone's music appears in Control Center and on the media keys *exactly like a Mac app*, and Telun could drop the Input Monitoring + Accessibility permissions it needs today. This is the single most valuable native change in the study.
- **Feasibility:** Native but non-trivial; **must be spiked first** (no-audio case unconfirmed).

### Drag and drop to the menu bar
- **Finding:** status-item buttons can register for dragged types (`.fileURL`); examples exist on both the button and its window [[Stack Overflow](https://kaweah.freedombox.rocks/kiwix/stackoverflow.com_en_all_2023-11/a/6493240)].
- **Interpretation:** dropping a file on the Telun glyph sends it to the current phone. This is the most Mac-like send gesture.
- **Feasibility:** Native but non-trivial (verify on macOS 26 and with `MenuBarExtra`; may need an AppKit `NSStatusItem`).

### Other native surfaces (background knowledge, not re-verified this session)
- `UNUserNotificationCenter`: categories, actions, text input, `threadIdentifier` grouping and time-sensitive interruption level. Telun already uses categories.
- **Share extension** puts "Telun" in every Share menu. **NSServices** are already used.
- `NSProgress` publishing with a file URL shows progress on the file in Finder [background].
- **App Intents** cover Shortcuts, Spotlight and Siri, and are the basis for Control Center controls.
- **SwiftUI `Settings` scene** gives standard ⌘, and window behaviour.
- **`MenuBarExtra(.window)`** closes when it loses focus. Pairing (where the user looks at the phone) therefore needs its own small window.

## Android

- **CompanionDeviceManager.**
  - **Finding:** CDM's association dialog plus `REQUEST_COMPANION_RUN_IN_BACKGROUND` / `…START_FOREGROUND_SERVICES_FROM_BACKGROUND` / `…USE_DATA_IN_BACKGROUND` exempt a companion app from battery optimisation. Presence is observed with `startObservingDevicePresence` (the String overload is deprecated in API 36). The docs frame presence around Bluetooth/BLE [[developer.android.com](https://developer.android.com/develop/connectivity/bluetooth/ble/background), [CDM reference](https://developer.android.com/reference/android/companion/CompanionDeviceManager)].
  - **Interpretation:** CDM would replace Telun's "please disable battery optimisation" plea with a single system dialog: "Allow Telun to manage MacBook Air?".
  - **Feasibility:** Native but non-trivial. Associating a **LAN peer** (not a BT device) is unverified, so spike it with the existing BLE link as the association anchor.
- **Live Updates.**
  - **Finding:** Android 16 adds progress-centric "Live Updates" on the lock screen, in the shade and as a status-bar chip. Samsung maps them to the Now Bar (One UI 8). Material 3 Expressive arrived later than Android 16 itself [[9to5Google](https://9to5google.com/?p=670386), [heise](https://heise.de/-10439941)].
  - **Interpretation:** file transfers are exactly what Live Updates are for.
  - **Feasibility:** Native but non-trivial (API 36+; fall back to a normal progress notification).
- **Already present:** Quick Settings tile, `MediaSession`, foreground-service types.
- **Not present:** Direct Share shortcuts per Mac, Navigation, `material-icons-extended`.
- **Background knowledge:** the Android Sharesheet with Direct Share targets; MediaStyle notifications for remote playback; predictive back; per-app language.

## Comparable products (background)
- **Apple Continuity:** Handoff, Universal Clipboard, iPhone Mirroring. Zero UI until needed; appears in existing system places (Dock, Control Center, notifications).
- **Microsoft Phone Link:** one big app window, a dashboard of everything. Telun should be the opposite.
- **KDE Connect:** feature-rich and settings-heavy. Telun should keep the capabilities and drop the settings.
- **iPhone Dynamic Island:** a transient, event-driven hardware-blending surface. This is the pattern the notch concept borrows, which is why it must stay transient.
