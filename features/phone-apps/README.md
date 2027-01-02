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

## Calendar

Next to a call (the notch's call card) and in the Phone and Messages windows, the Mac shows your next meeting and
whether the other person is busy. It reads Calendar on this Mac with EventKit; there is no Google sign-in and nothing
is sent to the phone or anywhere else (`CalendarAvailability.swift`).

- **Your next meeting** comes from your own calendars (not birthdays, subscribed calendars or someone else's).
  Free, cancelled and declined events are not meetings.
- **Their calendar** is a calendar whose *name* is one of the contact's e-mails, as Google and Exchange name a
  shared calendar (a local "On My Mac" calendar named so works too, handy for testing). The caller is matched to a
  contact by number, else by an unambiguous name. A calendar named with its own account's e-mail is yours, never theirs.
- **The contact card** has a Calendar section: the rest of their day (all-day first, then time ranges), or why there
  is nothing: no access yet (Allow Calendar Access), access off (Open System Settings), or no calendar of theirs.
- **Titles** of their meetings only with Labs ▸ Phone & Messages ▸ "Show event titles from shared calendars" (off,
  `settings.labs.calendarTitles`), and only when their calendar shares details; free/busy-only reads "Busy".
- **Access** is asked only from the Phone window (the header's calendar button or the contact card), never by the
  notch. The app needs the `com.apple.security.personal-information.calendars` entitlement: without it the
  hardened runtime denies access silently, with no prompt. To ask again: `tccutil reset Calendar dev.telun.mac`.
