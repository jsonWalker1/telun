# Telun

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

**Telun connects your Android phone and your Mac over your own network: notifications, calls, music,
clipboard, files, photos (even straight into your iCloud Photos) and more, with no account, no cloud service and no analytics SDK.**

- **Your phone, on your Mac.** Notifications, calls, what is playing, even your texts and contacts show up
  on the Mac, and you can act on them there.
- **Move things both ways.** Send files and text between the devices, and sync new phone photos to the Mac.
- **Stays on your network.** Devices talk directly, paired by QR code, over TLS 1.3. One phone can work
  with several Macs and each Mac with several phones.

> **Status: free beta.** It is tested on real hardware (a Samsung Galaxy S23 Ultra and a MacBook Air), but
> expect rough edges. There are no packaged releases yet, so for now you build from source:
> [docs/build.md](docs/build.md). Questions and bugs: [Issues](../../issues). New here? Read
> [CONTRIBUTING.md](CONTRIBUTING.md).

## What it does

Every feature can be switched off per device. A permission is asked only when you turn its feature on.

### Notifications and calls

| Feature | What you get | Status |
|---|---|---|
| **Notifications** | Phone notifications on the Mac, synchronized as *state*: what you dismiss on the phone disappears on the Mac, also after Clear All, a reconnect or a restart. Replies and actions where Android allows them, a per-app switch and click action, and a short note of what you missed after a reconnect | stable |
| **Notch** | Notifications and calls appear in the Mac's notch island | beta |
| **Calls** | See ringing, active, ended and missed calls on the Mac, and Answer, Decline or Hang Up there. The call itself and its sound stay on the phone. You can also ask the phone to place a call from selected text, the clipboard, a `tel:` link or the Services menu; it asks for confirmation by default | stable |
| **Telun Phone and Telun Messages** | Two Mac apps for your phone's calls and texts. Telun Phone has the keypad, contacts and recent calls; Telun Messages has your SMS and MMS conversations with attachments, and you send and receive texts there. Install them from Telun's Settings and they get their own icons in the Dock, Launchpad and Spotlight, like the Phone and Messages apps you know. Off by default; each Mac is allowed separately on the phone | stable, opt-in |

### Media, clipboard and files

| Feature | What you get | Status |
|---|---|---|
| **Media from the phone** | What plays on the phone (Spotify, YouTube, any media session) in the Mac menu bar with artwork, progress and controls; the Mac's media keys control the phone | stable |
| **Media on the Mac** | Control Music or Spotify on the Mac from the phone; optionally pause it during calls | stable |
| **Clipboard** | Text and rich text, sent to the device you choose; an Android Quick Settings tile | stable |
| **Files** | Streaming transfers with progress, cancel, retry and SHA-256 verification; received files go to `Downloads/Telun`. On the Mac: Services ▸ Send to Telun…, Send Files… and a Share extension. On Android: each paired Mac in the Share sheet and a Send to Mac action. Mac-to-Mac transfer is off by default | stable |
| **Photos to iCloud** | New photos and videos you take on the phone go straight into Photos on your Mac, and with iCloud Photos on they land in your iCloud library and on your other devices. Or send them to a folder you pick, or both: it is your choice. Only new photos by default; you can also send your existing library. Opt-in | stable |
| **Web links** | Send copied links, or a page from the Share sheet, to the other device | alpha |

### Devices and connection

| Feature | What you get | Status |
|---|---|---|
| **Several devices** | Several Macs per phone and several phones per Mac, with independent sessions and per-device feature switches. Notifications, calls and media go to one chosen Mac | stable |
| **Device status** | Battery, storage, memory, CPU and temperature of the other device, sampled only while you look at it | stable |
| **Find and Ping** | Make a device ring until you stop it, or send a short ping | stable |
| **Connection modes** | Automatic, Bluetooth only, or Disconnected, per device; quick actions as Control Center buttons on macOS 26+ | stable |
| **Hotspot** | The phone announces its hotspot, so the Mac reconnects when it joins it | stable |
| **Bluetooth fallback** | A backup path for connectivity over Bluetooth LE: when there is no shared Wi-Fi, or it drops, paired devices stay connected on a separate, authenticated link, and the features keep working except file transfers (and photo sync, which uses them). Off until you turn it on | beta, opt-in |
| **Honest status** | The menu-bar card shows the local network, Bluetooth and the player separately and never presents a stale state as live | stable |
| **Setup guide** | A guided first run on both devices | stable |

### On the phone

| Feature | What you get | Status |
|---|---|---|
| **Camera ring** | A ring and island around the phone's camera for your Mac's quick actions (Clipboard, Send files, Link to Mac, Ring Mac); needs Telun's accessibility service | stable, opt-in |
| **Webcam** | A Webcam button in the Mac notch shows your phone's camera on the Mac, with the lens and quality you choose. It is not a system-wide camera yet | beta, opt-in |

### Experimental, debug builds only

- **Remote input and screen share:** the phone as a Mac touchpad and keyboard, view-only screen sharing and
  Remote Start. They are not in release builds ([docs/releasing.md](docs/releasing.md)).
- **Books handoff:** Apple Books passages from the phone; the accessibility part is debug-only.

## How it works

- **Local first.** Devices find each other with Bonjour/mDNS and talk directly over TCP. In the code there
  is no account, no cloud service and no analytics or crash-reporting SDK.
- **Explicit trust.** Pairing is done by scanning a QR code and pins each device's signing identity. The
  connection is TLS 1.3 only, with both sides authenticated by those pinned identities. Data learned from
  discovery is never trusted before authentication.
- **Diagnostics without content.** An exportable, bounded event log helps explain connection problems;
  it never contains clipboard text, notification content, file names or network addresses.
- **Not independently audited.** The custom protocol and its use of cryptography have not had an
  independent human cryptographic review yet; see [SECURITY.md](SECURITY.md).

More: [ARCHITECTURE.md](ARCHITECTURE.md) · [wire protocol](docs/protocol.md) ·
[TLS design and threat model](docs/architecture/security/tls13/README.md) ·
[security testing](docs/security-testing.md).

## Permissions

Telun asks for a permission only when the related feature is turned on, and denying it disables only that
feature.

**Android:** notifications; notification access (forward notifications and their actions, media); phone
(call state and controls); contacts, call log and SMS (Phone & Messages only); photos and videos (photo
sync, files); camera (QR pairing and Webcam); Bluetooth (the Bluetooth fallback); an accessibility service
(camera ring); and an exemption from battery optimization so the connection stays alive.

**macOS:** Local Network (discovery and direct connections); Notifications (show phone notifications);
Input Monitoring (see the keyboard's media keys); Accessibility (let a media key meant for the phone stop at
Telun instead of also opening Music); Automation (control Music or Spotify from the phone).

## Documentation

| | |
|---|---|
| [docs/build.md](docs/build.md) | build and run, the Bluetooth fallback |
| [CONTRIBUTING.md](CONTRIBUTING.md) | build, test, conventions |
| [ARCHITECTURE.md](ARCHITECTURE.md) | layers, Core boundaries, where new code belongs |
| [features/](features/README.md) · [core/](core/README.md) | every feature and the Core, with where their code lives |
| [docs/](docs/README.md) | protocol, connectivity lifecycle, releasing, security testing |
| [SECURITY.md](SECURITY.md) | security model and how to report a vulnerability |

## Origin and how it is built

Telun started from an early MIT-licensed prototype by Semyon Mikhailov
([singeol/bridgey](https://github.com/singeol/bridgey)); the full history is kept and the origin is credited
in [NOTICE](NOTICE). It is built by one maintainer, Tomáš Zach, together with AI coding agents (most
commits carry a `Co-Authored-By: Claude` trailer), and features are tested on real devices before release.

## License

MIT, see [LICENSE](LICENSE) and [NOTICE](NOTICE).
