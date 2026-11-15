# Calls

**Answers:** what is happening with the phone's calls, and can I start or control a call from the Mac?

**Owns:** call-state resolution on Android ([CallsController](android/CallsController.md)), answer /
decline / hang up and audio routing through public telephony APIs, starting a phone call from the Mac
(selected text, clipboard, `tel:` links, Services menu), the Mac call card/overlay, and the remote
call state shown on the Mac (this feature's Peer State).
**Does not own:** notification forwarding — incoming calls are detected from the dialer's ongoing
`CATEGORY_CALL` notification, so calls **depend on the notifications feature**; the connection.
**Dependencies:** on Android the dependency is two-way (notifications ↔ calls): the notification
listener uses `CallsController` and call-type resolution, and the notification-generic
`notificationActionCandidates` / `NotificationActionCandidate` live in `CallsController.kt` (not
moved yet). On macOS only calls → notifications (`remoteNotificationRequestIdentifier`).

## Code
| | |
|---|---|
| `android/` | `CallsController` (state, controls, audio routes), `RemoteCallRequest` (executes a call the Mac asked for) |
| `macos/` | `Calls` (remote call state), `CallRequest` (number validation), `PhoneURLHandler` (`tel:`), `CallOverlayWindow` |
| still elsewhere | call handlers and `sendCall*` in the coordinators; detection hook in `BridgeyNotificationListenerService.kt` |

Policy: [docs/sms-call-policy.md](../../docs/sms-call-policy.md). Payloads: `calls.v1` / `calls.v2`
in [docs/protocol.md](../../docs/protocol.md) (`calls.v2` is defined but not sent).

## Rules
Call controls run only with call integration enabled and for authenticated action tokens. A
non-UI `InCallService` is not possible for a sideloaded app (`CONTROL_INCALL_EXPERIENCE`).

## Calls MVP A (signalling over the TCP session)
- **Telephony vs VoIP:** telephony = phone process (uid 1001) or the default/system dialer; everything
  else with `CATEGORY_CALL` is VoIP. Telecom actions and phone audio routes only for telephony; a VoIP
  call uses its app's own notification actions (`acceptRingingCall`/`endCall` are not assumed to reach
  a self-managed call). WhatsApp's call group summary is forwarded; one call id per app, so no duplicates.
- **Lifecycle on the Mac:** ringing → active → "Call ended", or ringing → "Missed call" (also in the
  menu bar status); shown 4 s, never a lasting active-call UI. An action sent from the Mac means the call
  was handled (ended, not missed). A removal is finished after 1 s, so a ringing → ongoing notification
  swap is not a false end. Disconnect clears the card without an outcome and keeps the call's phase for
  the resync; a resync never beeps. A call in progress shows a compact card that can be expanded.
- **Per-app switch:** Settings → Calls → "Show calls from this app" (Mac only, `callApps.v1`), e.g. off for
  WhatsApp when WhatsApp for Mac rings too; the app's messages still arrive.

**Call audio continuity is not part of MVP A.** The call's audio stays on the phone (or its Bluetooth
headset). **HFP/audio bridging is a future experimental POC requiring separate security review.**

Known limits:
- VoIP calls (WhatsApp): the Mac can answer or decline only through the app's own buttons. It cannot
  choose the audio route (speaker, Bluetooth headset) - the VoIP app owns its audio - and it cannot
  answer a video call as video (the camera is on the phone). Not planned now.
- A decline on the phone itself reads as "Missed call" (it cannot be told from the caller hanging up).
- Action tokens are deterministic (`H(notificationId, index)`) and one call id serves every call of an
  app, so a replayed old Answer could reach a later call (security finding CALL-1 in
  docs/SECURITY_STATUS.md). The fix - `callInstance` + `requestId` + `generation` - is a prerequisite
  for BLE Call Signalling v1 and protects TCP and BLE the same way.
- Calls go only over the TCP session; BLE call signalling is designed (v1) but not implemented.

## Tests
`tests/android/CallsControllerTest.kt`, `RemoteCallRequestTest.kt`; `tests/macos/CallsTests.swift`,
`CallRequestTests.swift`, `PhoneURLHandlerTests.swift`.
