# Telun

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

**Home: [telun.app](https://telun.app)**

**Telun connects your Android phone and your Mac over your own network: notifications, calls, music,
clipboard, files, photos (even straight into your iCloud Photos) and more, with no account, no cloud service and no analytics SDK.**

- **Your phone, on your Mac.** Notifications, calls, what is playing, even your texts and contacts show up
  on the Mac, and you can act on them there.
- **Made to feel native.** Telun tries to live where you already look, not in a window of its own: the notch,
  the menu bar, Services, the Share menu and the system Share sheet. See [below](#made-to-feel-native).
- **Move things both ways.** Send files and text between the devices, and sync new phone photos to the Mac.
- **Stays on your network.** Devices talk directly, paired by QR code, over TLS 1.3. One phone can work
  with several Macs and each Mac with several phones.

> **Status: free beta, all of it.** Telun does a lot, and every part of it is still beta: it is tested on real
> hardware (a Samsung Galaxy S23 Ultra and a MacBook Air) and works in daily use, but it is waiting for a big round
> of polish. Expect rough edges, and tell us about them. There are no packaged releases yet, so for now you build from source:
> [docs/build.md](docs/build.md). Questions and bugs: [Issues](../../issues). New here? Read
> [CONTRIBUTING.md](CONTRIBUTING.md).

## Made to feel native

Telun is not meant to be one more app you have to open. We try to wire every feature into the system, so that
sending a file or answering a call feels like part of the Mac and the phone themselves. It is a beta, and some edges are still rough.

**On the Mac**
- Drag a file anywhere and drop it on the notch island ("Drop to send") to send it to your phone
  (this needs the Accessibility permission).
- Select files or text in any app and use **Services ▸ Send with Telun…**, **Send Text with Telun** or **Call with Telun**,
  or **Share ▸ Telun**.
- Notifications, calls and media appear in the notch and the menu bar.

**On Android**
- Every paired Mac is a target in the top row of the system Share sheet, one tap away.
- A Quick Settings tile sends your clipboard to the Mac.
- Drag files from another app (split screen, DeX) onto Telun's home screen to send them.
- Telun Phone and Telun Messages are regular Mac apps you can pin to the Dock.

Behaviour differs between phone makers and Android versions.

## What it does

Every feature can be switched off per device. A permission is asked only when you turn its feature on.
Everything is beta; in the tables, **stable** means it works in daily use on our devices and is feature-complete
for now, **beta** means it is newer or has known rough edges, and **alpha** means early.

### Notifications and calls

| Feature | What you get | Status |
|---|---|---|
| **Notifications** | Phone notifications on the Mac, synchronized as *state*: what you dismiss on the phone disappears on the Mac, also after Clear All, a reconnect or a restart. Replies and actions where Android allows them, a per-app switch and click action, and a short note of what you missed after a reconnect | stable |
| **Notch** | Notifications and calls appear in the Mac's notch island, and you can drop files on it to send them to your phone | beta |
| **Calls** | See ringing, active, ended and missed calls on the Mac, and Answer, Decline or Hang Up there. The call itself and its sound stay on the phone. You can also ask the phone to place a call from selected text, the clipboard, a `tel:` link or the Services menu; it asks for confirmation by default | stable |
| **Telun Phone and Telun Messages** | Two Mac apps for your phone's calls and texts. Telun Phone has the keypad, contacts and recent calls (search, missed only), and shares a contact as a QR code or vCard ([details](features/phone-apps/README.md#sharing-a-contact)); Telun Messages has your SMS and MMS conversations with attachments, and you send and receive texts there. Install them from Telun's Settings and they get their own icons in the Dock, Launchpad and Spotlight, like the Phone and Messages apps you know. With Calendar on the Mac they also show your next meeting next to a call and whether the person you call is busy, read on the Mac only ([details](features/phone-apps/README.md#calendar)). Off by default; each Mac is allowed separately on the phone | stable, opt-in |

### Media, clipboard and files

| Feature | What you get | Status |
|---|---|---|
| **Media from the phone** | What plays on the phone (Spotify, YouTube, any media session) in the Mac menu bar with artwork, progress and controls; the Mac's media keys control the phone | stable |
| **Media on the Mac** | Control Music or Spotify on the Mac from the phone; optionally pause it during calls | stable |
| **Clipboard** | Text and rich text, sent to the device you choose; an Android Quick Settings tile | stable |
| **Files** | Streaming transfers with progress, cancel, retry and SHA-256 verification; received files go to `Downloads/Telun`. On the Mac: drag files onto the notch (it turns into a "Drop to send" target), Services ▸ Send with Telun…, Send Files… and a Share extension. On Android: each paired Mac in the Share sheet and a Send to Mac action. Mac-to-Mac transfer is off by default | stable |
| **Photos to iCloud** | New photos and videos you take on the phone go straight into Photos on your Mac, and with iCloud Photos on they land in your iCloud library and on your other devices. Or send them to a folder you pick, or both: it is your choice. Only new photos by default; you can also send your existing library. Opt-in | stable |
| **Web links** | Send copied links, or a page from the Share sheet, to the other device | alpha |

### Devices and connection

| Feature | What you get | Status |
|---|---|---|
| **Several devices at once** | Several Macs per phone and several phones per Mac, each with its own independent encrypted session, per-device feature switches and per-device connection mode. With several Macs, phone alerts follow the one you use (automatic routing). See [below](#several-macs-and-phones-at-once) | stable |
| **Device status** | Battery, storage, memory, CPU and temperature of the other device, sampled only while you look at it | stable |
| **Find and Ping** | Make a device ring until you stop it, or send a short ping | stable |
| **Connection modes** | Automatic, Bluetooth only, or Disconnected, per device; quick actions as Control Center buttons on macOS 26+ | stable |
| **Hotspot** | The phone announces its hotspot, so the Mac reconnects when it joins it | stable |
| **Bluetooth fallback** | A backup path for connectivity over Bluetooth LE: when there is no shared Wi-Fi, or it drops, paired devices stay connected on a separate, authenticated link, and the features keep working except file transfers (and photo sync, which uses them). Off until you turn it on | beta, opt-in |
| **Honest status** | The menu-bar card shows the local network, Bluetooth and the player separately and never presents a stale state as live | stable |
| **Setup guide** | A guided first run on both devices | stable |

### Several Macs and phones at once

Every installation is an equal peer. Pair as many devices as you like; none of them is the "main" one.

- **One independent session per device.** Each paired device gets its own authenticated session, outbox and
  state. A device that is slow or blocked can only block its own queue, and what one device knows about
  another never mixes with a third.
- **A device list, per-device cards.** The Mac panel and the phone list every paired device with its own state;
  Ping, Find, device status and clipboard go to the device you select.
- **Per-device switches.** Every feature can be turned on or off globally and per device, and each device has
  its own connection mode (Automatic, Bluetooth only, Disconnected).
- **Automatic routing: alerts follow you.** With several Macs, the phone sends its notifications, calls and
  now-playing to one Mac at a time, the *attention Mac*, and picks it for you. No setup:
  - The Mac you actually use takes over. Sending the clipboard from a Mac, Find, Ping or sustained
    input on it all count as "I am here", and a Mac that is asleep or locked away is not chosen.
  - It does not jump around. A Mac keeps attention while it is reachable (over Wi-Fi or Bluetooth), a short
    drop changes nothing, and a Mac that merely reconnects or wakes up does not steal it. Rate limits and
    quiet periods stop two Macs from ping-ponging, and a call in progress is never moved.
  - If the Mac that holds attention disappears, the best remaining one takes over by itself.
  - You stay in control: pick the Mac by hand any time, or turn automatic switching off per Mac. A Mac cannot
    turn it off on its own, the phone's user has to allow it.
  - Only the target Mac can dismiss or act on an alert, and the other Macs keep no copies. Going the other
    way, a Mac shows notifications from every eligible phone and answers each one to the phone it came from.
- **You choose the destination for the rest.** Files, web links and Books handoff go to an explicit device (one
  device: direct; several: you choose); photo sync goes to the Mac you picked and never falls back to another
  one; Phone & Messages is allowed per Mac on the phone, and its Mac windows are bound to a phone you chose.
  Mac-to-Mac file transfer exists and is off by default.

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
- **Diagnostics without content.** An exportable, bounded event log helps explain connection problems;
  it never contains clipboard text, notification content, file names or network addresses.
- **Security** is its own section below.

More: [ARCHITECTURE.md](ARCHITECTURE.md) · [wire protocol](docs/protocol.md) ·
[security testing](docs/security-testing.md).

## Security

Telun does not just "use TLS". TLS protects the pipe; it does not tell you who is on the other end. Telun adds
its own step on top: every connection must prove, with a long-term key created at pairing, that the other side
is the exact device you paired, and that proof is tied to that very TLS session. We designed this protocol
ourselves and it took a lot of work, and we say plainly below what has not been reviewed yet.

### How the connection is secured (TLS 1.3)

- **TLS 1.3 only.** The control connection runs on TLS 1.3 and nothing else; a connection that is not TLS 1.3
  is refused. Resumption and early data are switched off (on Android as far as the platform allows). The old
  application-level encryption layer and its handshake are removed, so there is no fallback to a weaker mode.
- **Certificates carry no authority.** On each connection both sides present a throw-away self-signed
  certificate that is kept only in memory. The platform accepts any certificate;
  trust is decided by a separate step.
- **Identity is checked separately (`tls.auth`).** Both sides sign a value bound to the TLS session (its
  exporter and the certificates of that connection) with their long-term P-256 identity key (ECDSA/SHA-256),
  including their role. Both signatures must be valid, and the peer's public key must match the key pinned when
  you paired. The key itself is never sent in the frames, only the signature.
- **Unknown devices get silence.** An unpaired or invalid device is disconnected without a reply. A malformed,
  oversized or out-of-order frame closes the connection without an error message, and before authentication
  only small frames are accepted.
- **Hardened listener.** Incoming connections are limited before TLS starts, must finish within 15 seconds,
  and signing work has a budget (the limits are starting values from measurements and are still being tuned).
- **Where the key lives:** see Your keys below.
- **Tested on both platforms.** The Swift and Kotlin implementations check the same shared test vectors,
  including negative cases ([vectors](protocol/test-vectors/tls13/README.md); frame-level negative vectors
  are still to be added).

### Your keys

- **One identity key per device.** Each device creates one P-256 identity key pair on first launch. The private
  half is generated by the platform, not by Telun code: by the Secure Enclave on a Mac that has one, by Android
  Keystore on the phone.
- **Mac with a Secure Enclave.** The private key is created inside the Secure Enclave and cannot be exported;
  the app only holds a reference that is useless on any other Mac. It is usable after the Mac's first unlock
  without a prompt, so reconnects work with the screen locked.
- **Mac without one, and older identities.** Use a software key in the Keychain. Identities created before
  hardware keys were added keep their software key so that existing pairings stay valid. The app shows which
  kind you have.
- **Android.** The key lives in Android Keystore, which keeps it in the phone's trusted execution environment
  (TEE) or in a StrongBox chip when the phone reports one; Telun does not require StrongBox and does not verify
  key attestation. The app reads where Android says the key is and shows "secure hardware" only when Android
  reports it. On a phone without secure hardware the key stays in software Keystore and the app says so.
- **No prompt on Android either.** The Android key is not tied to a screen unlock or to biometrics, so
  reconnects work while the phone is locked. App backup is disabled.
- **What it signs.** The identity key signs the `tls.auth` transcript described above and the pairing
  transcript. When you pair, the peer's whole public key is pinned, not a hash of it.
- **No silent replacement.** A lost key is never replaced silently: only an explicit "Reset identity" creates a
  new one, and every device you paired must be paired again. Forgetting a device removes its pin on this device;
  your own identity key stays.

### Pairing

1. The Mac shows a QR code with a one-time secret. The secret exists only in memory, is valid for 120 seconds,
   and sleep or a locked screen cancels it.
2. The phone scans it. Both devices show a 6-digit check code.
3. If the codes match, you press Accept on the Mac. Only then are keys stored.

Pairing itself runs over TLS 1.3 (ALPN `telun-pair/1`); the certificate proves nothing there either, the
protocol on top does the authentication. Forgetting a device is durable: it completes even after a crash, and the device must be paired again.

### Bluetooth fallback

Bluetooth is a fallback path. It is off until you turn it on, and only a device you already paired can
complete a connection; the phone rejects an unknown device ID before it does any key work. Someone in radio
range who knows the ID of a paired device can still start a handshake and receive the phone's public identity
key. It has its own encrypted channel
(not TLS): an ephemeral P-256 key exchange, a confirmation proof, and identity-key signatures over the
handshake transcript. The presented identity key must equal the pinned one, and trust is checked again at
confirmation. Each direction has its own keys and every message is AES-GCM encrypted with a sequence number: a
replayed, reordered, missing or modified message closes the connection. The phone accepts at most 4 Bluetooth
connections, closes unauthenticated ones within 10 seconds, keeps one authenticated connection per device,
bounds its queues, and closes a link that is silent for 15 seconds. Protection against rotating-address slot
exhaustion is partly mitigated, not solved.

### What we do not claim

- **No independent human cryptographic review yet.** The protocol and our use of cryptography have not been
  reviewed by an outside cryptographer. We have done internal audits; they are in
  [docs/architecture/security/tls13/](docs/architecture/security/tls13/README.md).
- **The Bluetooth channel is our own design** (not TLS, not Noise). It has not had the review the TLS part
  has had, and it carries notification, clipboard and call data when you turn it on.
- **Known and accepted limits:** a device that knows a paired device's ID can start a handshake with it
  (TLS and Bluetooth); a photo of the QR code can beat your phone during the short pairing window; there is no
  remote revocation; code running inside Telun's own process can ask for signatures.
- Encryption does not hide that Telun traffic exists, which devices talk to each other, or roughly how much
  data moves. It does not protect a device that is already compromised.
- Bluetooth is one more way for a device within radio range to try to reach Telun.

Details for experts: [docs/protocol.md](docs/protocol.md) ·
[docs/architecture/security/tls13/](docs/architecture/security/tls13/README.md) · [SECURITY.md](SECURITY.md).

## Permissions

Telun asks for a permission only when the related feature is turned on, and denying it disables only that
feature.

**Android:** notifications; notification access (forward notifications and their actions, media); phone
(call state and controls); contacts, call log and SMS (Phone & Messages only); photos and videos (photo
sync, files); camera (QR pairing and Webcam); Bluetooth (the Bluetooth fallback); an accessibility service
(camera ring); and an exemption from battery optimization so the connection stays alive.

**macOS:** Local Network (discovery and direct connections); Notifications (show phone notifications);
Input Monitoring (see the keyboard's media keys); Accessibility (let a media key meant for the phone stop at
Telun instead of also opening Music, and drop files on the notch); Automation (control Music or Spotify from the phone);
Calendar (Phone & Messages: your next meeting and whether the person you call is busy, read on this Mac only);
Microphone (voice notes in Messages); Photos (add synced and received photos).

## Feedback

I would be really glad if you try Telun and tell me how it went: what works, what breaks, what is confusing,
what is missing. Even a short note helps. Open an [issue](../../issues) (the templates ask for the versions of
both apps and redacted logs), or look at [telun.app](https://telun.app) for the project's home and more
information. If you found a security problem, please report it privately, see [SECURITY.md](SECURITY.md).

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
