# Product strategy

## Target user
A person who uses an **Android phone with a Mac** and wants them to work together the way an iPhone
works with a Mac, without accounts, cloud services or giving data to a vendor. Technically comfortable
enough to install from source today; later, anyone who can install a Mac app and an APK.

## Jobs to be done (JTBD: what the user "hires" Bridgey for)
| Job | Today's Bridgey answer |
|---|---|
| "When something happens on my phone while I work on the Mac, let me notice and handle it without picking up the phone." | Notifications, calls, media |
| "When I have something on one device, get it to the other one now." | Clipboard, files, photos, handoff links |
| "Keep my devices working together when I move around or my Mac sleeps, without fiddling." | Reconnect, multi-device, BLE fallback (experimental) |
| "Do this without trusting a company with my data." | Local-first, no accounts, no telemetry |
| "Let me trust that only my devices are connected." | Explicit pairing, visible trust (weak today: SV2-F1) |

A proposal that does not serve one of these jobs needs a stated new job and evidence for it.

## Competitive frame (for context, not to copy)
Apple Continuity (the experience bar), KDE Connect (open-source, cross-platform; similar pairing
weaknesses: CVE-2025-32898 per maintainer research), Microsoft Phone Link / Intel Unison (account- or
vendor-bound), LocalSend (file sharing only). Bridgey's distinct promise: **native on both sides, local,
private, multi-device peers**.

## What Bridgey will not be (unless the user decides otherwise)
- A cloud service, account system or relay operator.
- A telemetry- or analytics-driven product.
- A remote-desktop or device-management suite.
- An iOS companion.
- A plugin marketplace (features are compiled in; `ARCHITECTURE.md` §Features).

## Strategic constraints
- One part-time maintainer: every item must be shippable in small steps and must not leave the
  repository in a half-migrated state.
- Security debt is real (SECURITY_STATUS §A). New features that widen exposure (new transports, new
  permissions, data leaving the device) compete with closing that debt.
- Hardware validation is a bottleneck (one phone, one or two Macs). Prefer scope that can be validated
  on that hardware.
