# Telun beta

The first public beta of Telun, a local bridge between an Android phone and a Mac: notifications, media,
clipboard, files, photos, calls and more over your own network, without an account, a cloud service or
telemetry. The beta is free. It is software in active development, all of it beta and still waiting for a big round of polish: please report what
breaks.

## What is in it

Notifications synchronized as state, media continuity, clipboard, file transfers, photo sync, calls
(Answer / Decline / Hang Up on the Mac), device status, Find and Ping, and several Macs per phone and
several phones per Mac. The control connection and QR pairing use TLS 1.3 only. See the
[README](README.md) for what each feature does.

## What is not in it

- Remote input (the phone as a Mac touchpad and keyboard) and screen sharing are Labs features and
  only in debug builds.
- The Bluetooth fallback (a backup path when there is no shared Wi-Fi) is off until you turn it on in the
  setup guide or in Settings. Features keep working over it except file transfers.

## Requirements

- Android 12 or newer, macOS 15 or newer, both on a reachable local network.
- Pair by scanning the QR code shown on the Mac with the phone.

## Files

- `Telun-Android.apk`: the Android app.
- `Telun-macOS.dmg` / `Telun-macOS.zip`: the macOS app.
- `SHA256SUMS-*`: checksums of the downloads.

## Known limitations

- This beta has not been independently security-audited ([SECURITY.md](SECURITY.md)).
- Call and notification behaviour differs between phone makers; it is tested mainly on Samsung.
- Anything not listed above may not work yet. Open an issue with the version of both apps and
  redacted logs; feedback of any kind is very welcome. More at https://telun.app.

Built with AI coding agents and tested on real devices.
