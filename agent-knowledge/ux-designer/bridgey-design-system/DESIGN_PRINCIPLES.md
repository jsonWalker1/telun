# Design principles

Ordered: when two conflict, the earlier one wins.

## 1. Truthful
Never show a state Bridgey has not verified. "Connected" means an authenticated session exists now;
"Sent" means the peer acknowledged; a command result is confirmed, no answer, or not applied
(`README.md` "Truthful status"). When unsure, say what is known ("Last seen 3 min ago"), not what is hoped.

## 2. Trust is explicit and legible
Pairing, forgetting and granting features are deliberate acts with clear consequences. The user can
always see which devices are trusted, which are connected, and what each may do. Never train the user to
click through security prompts: no unsolicited or one-sided verification prompts (MD11-F1).

## 3. Quiet by default
Bridgey lives in the menu bar and the background. Prefer status that is visible when looked for over
interruptions. Alerts only for actions that are uncommon and cannot be undone, or for errors the user
must act on (Apple HIG Alerts: "Use alerts sparingly"; "Avoid using an alert merely to provide
information"). No alert at launch.

## 4. Native, not themed
Use system controls, system fonts and semantic system colours. A Mac surface must be indistinguishable
in behaviour from a well-made Apple utility; an Android screen must follow Material 3 and Android
conventions. No custom window chrome, no web-style cards on the Mac, no iOS look on Android (HIG
Windows: "Avoid creating custom window UI").

## 5. Peers, not a master
No device is shown as "main". The UI shows peers, then the selected peer. Every action names its
target device (`ui/README.md` MD-4b). The preferred device is shown as the user's choice, never as a
system role.

## 6. Private by design, and say so
Show what leaves the device when the user enables a feature (e.g. "Notification text is sent only to
<device>"). Ask for a permission only when the user starts the feature that needs it, with a reason in
plain words (HIG Privacy; Android permission guidance).

## 7. Accessible to everyone
Every control has a label, every state is announced, nothing is conveyed by colour alone, everything
works from the keyboard on the Mac and with TalkBack on Android. See `ACCESSIBILITY.md`.

## 8. Calm under failure
Networks drop, Macs sleep, phones doze. Failure states are designed states with a next step, not error
codes. Recovery never requires reinstalling.

## 9. Small and incremental
Prefer the smallest change that fixes the user problem in both platforms consistently. Large redesigns
are proposed as a sequence of shippable steps.
