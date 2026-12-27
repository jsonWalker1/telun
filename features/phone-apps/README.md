# Phone & Messages on the Mac

**Answers:** can I see my phone's contacts, recent calls and text conversations on the Mac, and send a text from there?

On the Mac it is two small apps, **Telun Phone** (keypad, contacts, recent calls) and **Telun Messages** (SMS and MMS
conversations, with photos, GIFs, voice notes and videos). They live inside Telun.app (`macos/Launchers/`,
built by `macos/build-app.sh`), are copied to `~/Applications` from Telun's Settings, and open Telun's windows through
`telun://phone` and `telun://messages`, so they can sit in the Dock, Launchpad and Spotlight. The Mac asks the phone with `phone.request` and the
phone answers in `phone.page` pages ([protocol](../../docs/protocol.md), "Phone & Messages on the Mac").
The Mac keeps its copy in memory only: nothing is written to disk, and it is cleared when the phone changes or the
feature is turned off.

- **Off by default** on both devices. The phone allows each paired Mac separately; a Mac paired later has no
  access until it is allowed.
- **Permissions (Android):** contacts, call log and SMS, asked only when the feature is turned on.
- **Code:** Android `android/` (`PhoneAppsProtocol`, `PhoneAppsData`, `PhoneAppsRequests`, `MmsPdu`),
  macOS `macos/` (`PhoneApps`, `PhoneAppView`, `MessagesAppView`, `MessagesAttachments`, windows and style),
  tests in `tests/`.
- The app's settings still call this switch "Labs" (the stored keys start with `labs.`); it is not a debug-only feature.
