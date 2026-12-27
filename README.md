# Telun

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Telun connects Android phones and Macs on your local network — notifications,
media, clipboard, files, photos, calls and more — without accounts, a cloud
service, or telemetry. Every installation is an equal peer: one phone can work
with several Macs, and each Mac with several phones.

> **Start here:** [CONTRIBUTING.md](CONTRIBUTING.md) — how to build, test and contribute;
> [docs/](docs/README.md) — documentation.

> **Status:** under active development. `main` holds the stable line;
> new work lands on feature branches first and is tested on real hardware
> (Samsung Galaxy S23 Ultra + MacBook Air) before it is merged. There are no
> packaged releases yet — build from source (see below).

## What it does

| Feature | What you get | Status |
|---|---|---|
| **Multi-device** | Independent, encrypted sessions per device; per-device feature settings; an explicit preferred device that is never silently replaced | stable, hardware-tested |
| **Notifications** | Android notifications on the Mac, synchronized as *state*: what disappears on the phone disappears on the Mac (Clear All, reconnects, restarts); actions and replies where Android exposes them; per-app click actions | stable, hardware-tested |
| **Media Continuity** | What plays on the phone (Spotify, YouTube, any `MediaSession`) appears in the Mac menu bar with artwork, progress and controls; the Mac's Play/Pause/Next/Previous keys control the phone; every command reports its real result (confirmed / no answer / not applied) | stable, hardware-tested |
| **Clipboard** | Text and rich text, sent to the device you choose | stable |
| **Files** | Streaming transfers with progress and cancellation; interrupted transfers can be retried | stable |
| **Photos** | New phone photos and videos sync to a Mac folder or Photos.app, with backlog control | stable |
| **Calls** | Call state and Answer / Decline / Hang Up on the Mac; start a call from selected text, the clipboard or a `tel:` link | stable |
| **Device status** | Battery, storage, memory, CPU and temperature of the other device (sampled only while you look at it) | stable |
| **Find & Ping** | Ring a device, or send a lightweight ping | stable |
| **Handoff** | Send web links and Apple Books passages between devices | alpha; the Books and accessibility parts are Labs (debug builds only) |
| **Bluetooth link** | A separate, authenticated BLE link to the same device; small control messages (not file transfers) keep working when Wi-Fi drops | opt-in, off by default |
| **Remote input / screen share** | Phone as a Mac touchpad and keyboard; view-only screen sharing | Labs: debug builds only, not in releases |

## How it works

- **Local first.** Devices find each other with Bonjour/mDNS and talk directly over
  TCP. Nothing leaves your network.
- **Explicit trust.** Pairing is done by scanning a QR code and pins each
  device's signing identity; the connection is TLS 1.3 only, with both sides
  authenticated by those pinned identities. Data learned from discovery is never
  trusted before authentication.
- **Small Core, many features.** A feature-blind Core owns identity, trust,
  presence, connections, messaging and authorization. Everything you see is a
  feature built on top and owns its own state and messages.
- **Truthful status.** The menu-bar card shows the local network, Bluetooth and
  the player separately, and never presents a stale state as live.
- **Diagnostics without content.** An exportable, bounded event log helps explain
  connection problems; it never contains clipboard text, notification content,
  file names, or network addresses.

More detail: [ARCHITECTURE.md](ARCHITECTURE.md) · [wire protocol](docs/protocol.md) ·
[security model](SECURITY.md) · [security testing](docs/security-testing.md).

## Repository guide

| Start here | |
|---|---|
| [ARCHITECTURE.md](ARCHITECTURE.md) | layers, Core boundaries, security model, where new code belongs |
| [core/](core/README.md) | identity, trust, presence, connection, messaging, authorization, lifecycle |
| [features/](features/README.md) | every feature, what it owns and where its code lives |
| [diagnostics/](diagnostics/) | persistent diagnostics, peer reachability, retry analysis |
| [platform/](platform/README.md) · [app/](app/README.md) · [ui/](ui/README.md) | OS adapters, composition and lifecycle, shell UI |
| [protocol/](protocol/README.md) | wire contract and test vectors |
| [docs/](docs/README.md) | cross-cutting docs, status and test reports |

Source is moving from the platform folders (`android/`, `macos/`) into this domain
layout; each domain README says where its code lives today.

## Build and run

### macOS (15+)

```bash
swift test                 # from the repository root
cd macos && ./build-app.sh # builds .build/debug/Telun.app
open .build/debug/Telun.app
```

Quit a running Telun before rebuilding. `build-app.sh` signs with an
"Apple Development" certificate when one is in the keychain (a free Apple ID is
enough), which keeps the app's identity stable so macOS does not ask for Keychain
access after every rebuild. If the certificate shows as not valid, import Apple's
intermediate [AppleWWDRCAG3.cer](https://www.apple.com/certificateauthority/AppleWWDRCAG3.cer).
Set `TELUN_ADHOC_SIGNING=1` to force ad-hoc signing.

### Android (12+)

Requires Android Studio's bundled JDK and Android SDK 36.

```bash
cd android
./gradlew :app:testDebugUnitTest :app:assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

Never commit an Android keystore.

### Bluetooth link

Off until you turn it on, on both devices: in the setup guide or in Settings (Mac: **Setup → Bluetooth link**;
Android: the Bluetooth step). It keeps the phone connected to the Mac when there is no shared Wi-Fi.
The apps say what it means before you enable it: it is one more way for a device within radio range
to try to reach Telun, it uses the same pairing as Wi-Fi, and only devices you have already paired
can connect. The link is authenticated separately.

Over Bluetooth only small control messages travel (notifications, clipboard, calls, media and
similar); **file transfers need the network connection**.

## Permissions and privacy

Telun asks for a permission only when the related feature is turned on, and
denying it disables only that feature.

**Android**
- Notifications — keep the connection, transfers and Find Device visible.
- Notification access (optional) — forward notifications and their actions.
- Phone (optional) — call state and controls; no contacts or call history.
- Photos and videos (optional) — photo sync.
- Accessibility service (optional) — remote input only.
- Bluetooth (optional, experimental) — the BLE fallback link.

**macOS**
- Local network — discovery and direct encrypted connections.
- Notifications (optional) — show phone notifications.
- Input Monitoring (optional) — see the keyboard's media keys.
- Accessibility (optional) — let a media key meant for the phone stop at Telun
  instead of also opening Music; also used by Books handoff. Other keys and the
  Mac's own playback are left to macOS.
- Automation (optional) — control Music/Spotify on the Mac from the phone.

Received files go to `Downloads/Telun` on both platforms.

## Contributing

Keep changes narrowly scoped and independently testable. New features should
define their capabilities, messages, permissions, privacy impact and failure
behavior. Contributions are licensed under the MIT License.

## License and credits

MIT — see [LICENSE](LICENSE). Maintained by Tomáš Zach. Telun grew out of an
early MIT-licensed prototype by Semyon Mikhailov
([singeol/bridgey](https://github.com/singeol/bridgey)).
