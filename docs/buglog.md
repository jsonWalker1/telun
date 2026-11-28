# Bug log

One line of history per incident, newest first. The incident ID goes everywhere the bug shows up: code
comments, commit messages, release notes, the board (Telun todolist) and the reply to whoever reported it.

**IDs:** `TLN-0001`, `TLN-0002`, … in order, for incidents found by the team or written up by hand.
Reports sent from the app's "Report a problem" (REL-19/20) will carry their own random ID (`TLN-7K3Q`);
a log entry for one keeps that ID.

**Status:** open · fixed (not tested) · verified (hardware) · not a bug · won't fix

| ID | Date | Reported by | Summary | Status | Board | Fix |
|---|---|---|---|---|---|---|
| TLN-0015 | 2026-11-27 | owner | **Regression:** pairing two MacBooks no longer works — Telun asks for a QR code a Mac can't scan. Mac↔Mac pairing used to work with the six-digit code (telemetry shown; features macOS has natively disabled, the rest usable); the QR milestone replaced that path. | open (needs a Mac↔Mac pairing path, e.g. code shown/typed or compared; security-reviewer first) | PROD-29 | – |
| TLN-0014 | 2026-11-27 | owner | Huawei P10 (EMUI): Telun worked, after a phone restart nothing connects, Bluetooth on or off. Likely EMUI "App launch" management (no auto-launch / background after reboot). | fixed (not tested): cause found in the Huawei debug log | HW-21 | NSD resolves serialized + retried (`NsdDiscoveryService`): before Android 14 a second resolve fails with code 3 (FAILURE_ALREADY_ACTIVE) and was never retried, so with two Macs on the network one Mac was never found |
| TLN-0013 | 2026-11-27 | owner | First pairing of a new phone (Redmi Note 8 Pro, Android 10, MIUI 12) fails: the phone says the pairing failed; a later attempt worked. Bluetooth was off on the phone at first. No log of the failed attempt (logging started after it). Owner: turning Bluetooth off and on again made it work. | fixed (not tested): cause found in the Huawei debug log | PROD-28 | NSD resolves serialized + retried (`NsdDiscoveryService`): before Android 14 a second resolve fails with code 3 (FAILURE_ALREADY_ACTIVE) and was never retried, so with two Macs on the network one Mac was never found |
| TLN-0012 | 2026-11-26 | owner | A text sent to a new number shows twice in the Mac Messages window. The sent text waited in thread 0; the phone's copy arrived in the new conversation and was never matched with it. | fixed (not tested) | PROD-27 | waiting texts join their conversation when it arrives, so the phone's copy confirms them |
| TLN-0011 | 2026-11-26 | owner | Notifications don't show in the notch while Spotify plays; the unread dot also disappears behind the music. | dot fixed (not tested); moments open (need repro) | PROD-26 | the dot shows beside the equaliser |
| TLN-0010 | 2026-11-26 | owner | Notch on: notifications also came as Notification Center banners (full-screen apps, no notch on the Space) and then showed twice. Owner rule: with the notch on, notifications are in the notch and nowhere else. | fixed (not tested) | PROD-25 | notch on = never a Notification Center banner; the island also shows in full-screen Spaces; notch off in Settings = Notification Center |
| TLN-0009 | 2026-11-26 | owner | The notch shows a caller as a cut raw number ("+420777…") although there is room. | fixed (not tested) | PROD-24 | contact name from this Mac's contacts, else the whole grouped number; ringing 3.2× wide; a number loses leading digits, never the end |
| TLN-0008 | 2026-11-26 | owner | During a call the notch only shows the call: no file drop, no overview, no way to keep working. | fixed (not tested) | PROD-24 | drag and overview win over an active call; a click opens the overview with the call first (Hang Up etc.); ringing stays exclusive |
| TLN-0007 | 2026-11-24 | owner | A "Volat" (Call) item in the notch that can't be dismissed. Phone had no such notification; not reproduced. | open (needs a screenshot) | – | – |
| TLN-0006 | 2026-11-24 | owner | Message on a contact in the Phone window opens Contacts, not the conversation. Not reproduced on the newer build. | open (needs repro) | – | – |
| TLN-0005 | 2026-11-26 | owner | Two displays: notch click on the built-in display → "Open notification from …" dialog takes the keyboard but no mouse clicks; works when clicked on the external display. The open notch panel (above the menu bar) covered the dialog on the same screen. | fixed (not tested) | PROD-20 | dialog and app chooser above the notch's level (`NotchLevels.aboveNotch`) |
| TLN-0004 | 2026-11-26 | owner | Clearing a notification in the notch doesn't clear it on the phone. Cause: that Mac wasn't the notification target, the phone ignores commands from other Macs. | not a bug (UX) | PROD-23 | UX proposal in PROD-23 |
| TLN-0003 | 2026-11-25 | owner | Media keys ⏪/⏩ jump 15 s (30 s on a double event) instead of previous/next track. | fixed (not tested) | PROD-21 | F7/F9 → previous/next |
| TLN-0002 | 2026-11-25 | owner | Notch click → "Open notification from …" dialog: keyboard works, mouse doesn't. | fixed (not tested); multi-display variant TLN-0005 | PROD-20 | dialog opens after the click is over, Telun active |
| TLN-0001 | 2026-11-25 | owner | Phone & Messages over Bluetooth didn't work on the work Mac; calling from the Phone window needed Wi‑Fi. | fixed (not tested) | PROD-18 | any allowed Mac over the link, contacts/recents/card over the link, calls over the link; security review PA-C1..C4 |
