# Bridgey — product facts

Checked 2026-11-01 against `README.md`, `ARCHITECTURE.md`, feature READMEs and `docs/SECURITY_STATUS.md`.

## 1. What Bridgey is

An open-source (MIT), **local-first** bridge between Android phones and Macs on the same local
network: notifications, media, clipboard, files, photos, calls and more, **without accounts, a cloud
service or telemetry** (`README.md:5–8`). Every installation is an **equal peer**: one phone can work
with several Macs and each Mac with several phones.

**Positioning:** a small, native subset of what Apple Continuity gives iPhone users, plus the
practical core of KDE Connect, for people who use an Android phone with a Mac. It is not a
cross-platform remote-desktop suite, not a cloud sync service, and not a device-management tool.

**User problem it solves:** an Android phone and a Mac do not cooperate. Notifications, calls,
media, links and files stay on the device where they arrived. Bridgey makes the devices you own
work together on your own network, privately.

## 2. Stage and users

- Under active development; **no packaged releases**, build from source (`README.md:10–13`).
- `main` = stable line; feature work on feature branches (current: `feature/multi-device`).
- Real-hardware testing on **Samsung Galaxy S23 Ultra + MacBook Air** before merge (`README.md:11–12`).
- Developed **part-time by one maintainer**, incrementally, alongside other work. Scope control and
  low-risk, reversible steps matter more than breadth.
- Actual users today: the maintainer's own devices. There is no user-research base or analytics, and
  by principle there will be no telemetry. Evidence about users comes from the maintainer's use,
  issue reports, and comparable products.

## 3. Feature status (from `README.md:15–29`, verify in `features/<x>/README.md` before relying)

| Feature | Status | Notes |
|---|---|---|
| Multi-device (sessions per device, per-device settings, explicit preferred device) | IMPLEMENTED, HW-tested | MD-1…MD-10 |
| Notifications (state sync, actions, replies, Clear All) | IMPLEMENTED, HW-tested | |
| Media Continuity (now playing, controls, media keys, truthful command results) | IMPLEMENTED, HW-tested | |
| Clipboard (text, rich text, to a chosen device) | IMPLEMENTED | |
| Files (streaming, progress, cancel, retry) | IMPLEMENTED | |
| Photos (sync to folder or Photos.app, backlog control) | IMPLEMENTED | |
| Calls (state, answer/decline/hang up, start a call from the Mac) | IMPLEMENTED | |
| Device status (battery, storage, memory, CPU, temperature; sampled only while viewed) | IMPLEMENTED | battery-conscious by design |
| Find & Ping | IMPLEMENTED | |
| Handoff (web links, Apple Books passages) | EXPERIMENTAL (alpha) | |
| Bluetooth fallback (authenticated BLE link; media only) | EXPERIMENTAL (debug builds, off by default) | P3 handshake needed before wider use |
| Remote input / screen share (KVM touchpad, view-only screen) | EXPERIMENTAL | |
| QR pairing | IMPLEMENTED over TLS 1.3 (`pair-v1`, `docs/architecture/security/tls13/pairing-tls.md`; payload and trust rules in `docs/QR_PAIRING_V1.md`); human crypto review pending | fixes first-pairing MITM SV2-F1 |
| Record layer v2 (per-direction keys, authenticated metadata) | SPECIFIED as direction only | fixes SV2-F3–F5 |
| Ephemeral sharing with unknown devices (AirDrop-like) | SPECIFIED in `ARCHITECTURE.md` (not implemented) | |
| Visibility modes (Hidden … Everyone nearby) | SPECIFIED | stable TXT `id` enables tracking today |
| UDP/QUIC channels for KVM/gaming | SPECIFIED as future | |
| Cloud relay fallback | Research only (`docs/md11/06-cloud-fallback-research.md`) | conflicts with local-first; not planned |

## 4. Product principles (non-negotiable unless the user decides otherwise)

1. **Local first.** Devices talk directly on the local network. No feature may *require* a cloud
   service or account. Content and files stay local by default.
2. **No telemetry.** No usage analytics, no third-party SDKs that report usage (QR scanner choice
   rejected ML Kit for this reason, per maintainer notes).
3. **Peers, not a master device.** No device is primary. `selectedDeviceId` is UI state; the
   preferred device is an explicit user choice for legacy single-peer features and is never
   silently replaced.
4. **Explicit trust.** Pairing is a deliberate act; discovery data is never trusted before
   authentication. Identity, trust, presence and authorization stay separate.
5. **Truthful status.** Never present stale state as live; report the real result of commands.
6. **Battery-conscious.** Telemetry samples only while the user looks at it; core connectivity,
   notifications, clipboard and calls keep working in the background.
7. **Least privilege.** No broad permission expansion without explicit approval. Each new OS
   permission is a product and privacy cost that must be justified.
8. **Diagnostics without content.** Exports never contain clipboard text, notification content,
   file names or network addresses.
9. **Native on each platform.** Feel like a Mac app on the Mac and an Android app on Android; the
   same concepts and outcomes, platform-appropriate presentation.

## 5. Direction (ordered as recorded in `docs/SECURITY_STATUS.md` §H, not a commitment)

Soak the handshake hotfix → QR pairing (spec rev 3, review, implementation) → record layer v2 → BLE
handshake P3 before BLE is offered widely → identity rotation and revocation. Product-side open items
include default feature grants for new devices (MD11-F8), forget UX (MD11-F2) and connectivity
diagnostics. A human cryptographic review is required before wider use.

## 6. What agents must not assume

- That a documented design is implemented: check the "Today" column in `ARCHITECTURE.md` and the code.
- That Bridgey is secure against an active LAN attacker. It is not today (SECURITY_STATUS §A).
- That BLE carries general traffic. It carries three media kinds only, and only in debug builds.
- That there is a server, account, push service or App Store distribution.
- That UI selection means routing.
- That generic SaaS practices (analytics, A/B tests, funnels, growth metrics) apply.
- That iOS is a target. It is not. Mac↔Mac pairing exists; new Mac↔Mac pairing is excluded from QR v1
  (maintainer decision, recorded in QR spec §0).
