# Roadmap after 0.6.0-rc.3 (2026-11-17)

Order agreed on 2026-11-17. Each phase leaves both apps working and deployable.

| # | Phase | State |
|---|---|---|
| 1 | Release 0.6.0 on the current code | rc.3 on `main` (`4a81f08`), on both Macs and the phone; in daily use as the soak test |
| 2 | UI state model: one model between the core and the UI, on both platforms | done 2026-11-18 (steps 1–4) |
| 3 | Reskin (Telun, dark Ink) on top of the state model | **next** |
| 4 | Core rewrite (strangler): new core beside the old one, features moved one by one | not started |

## 1. Release 0.6.0

The rc.3 build is in daily use. Open checks before 0.6.0:
- a BLE-only run longer than one hour, and overnight,
- Forget on hardware,
- a second Mac with BLE.

Release means a `git push` of `main` only (private repository, no tag, no GitHub Release).

## 2. UI state model

**Problem.** The UI reads the core's objects directly:
- Mac: the UI uses about 80 members of `Pairing.swift` (5,784 lines), 33 of them `@Published`.
- Android: `MainActivity.kt` uses about 52 members of `PairingCoordinator.kt` (4,795 lines), which holds
  about 48 state holders.

A reskin on top of that would bind the new UI to the old core, and a core rewrite would have to keep
every member the UI touches.

**Goal.** One read-only state model per platform, and a small set of actions the UI may call. The UI
reads only the model and calls only the actions. The core fills the model. The new core (phase 4) fills
the same model later. The existing `DeviceList` and `DeviceCore` are the starting point.

**Not changed:** pairing, QR, handshake, `ChannelSecurity`, crypto, the trust registry, P3 BLE
admission, the identity model and the wire protocol. Core logic stays as it is; only the path from the
core to the UI changes.

| Step | Content | Estimate |
|---|---|---|
| 0 | Design: the model's fields, the UI actions, the mapping from today's members. Doc only, no code. | ½ day |
| 1 | Devices and connection: TCP / BLE / looking, battery, the BLE note, per-device status | 1½–2 days |
| 2 | Features and availability: what works over BLE, what needs Wi-Fi, permissions | 1 day |
| 3 | Notices and one-off messages: errors, "needs Wi-Fi", pairing prompts | 1 day |

Each step has unit tests for the model and a short HW smoke test (phone with both Macs, Wi-Fi off/on for
BLE). Total about 4–6 working days, plus about 1 day of tests spread over the steps.

**Done when:** no UI file reads a member of `Pairing` / `PairingCoordinator` other than the model and
the action set, and the tests and the HW smoke test pass.

## 3. Reskin

On top of the state model. Inputs:
- the Telun v3 notch study (dark Ink only),
- the macOS integration study,
- `design/telun-brand-study/IMPLEMENTATION_PROMPT.md` (M1–M8).

These live in `design/` and are not committed. UI strings stay "Bridgey" until a rename is decided.

## 4. Core rewrite

A strangler rewrite: the new core beside the old one, features moved one by one, filling the state
model from phase 2. Rough estimate from the upstream audit (2026-11-01): 6–10 weeks.

Order:
1. Session and handshake as an explicit state machine (root of F12/F13/F15); authenticated acks and
   cancel.
2. File transfer with flow control instead of base64 chunks.
3. The remaining features.

Needs security-reviewer, and human cryptographic review before wider use.

Before it starts, `git blame` is measured again to see how much upstream code is left and where (the
2026-11-01 figure was 16.7 %).

## Security review backlog (user 2026-11-22: one review at the end)

The user asked to hand everything below to security-reviewer in one go once the features are done.
Each item names the code and the question to answer.

1. **Folder send: a path from the peer names folders on the phone.**
   - Mac: `features/files/macos/FolderSend.swift` (walk, hidden files and links skipped, packages zipped
     with `ditto`), `Pairing.swift` `sendFolder` / `sendPackage`, optional `folder` and `folderBatch`
     in the encrypted `files.offer` payload.
   - Android: `features/files/android/FolderPaths.kt` (checks the path: no `..`, separators, control
     characters, bounded depth), `PairingCoordinator.kt` `receiveFileOffer` (top folder renamed per
     batch, never merged), `IncomingFileTransfer` `RELATIVE_PATH` under `Download/Telun`.
   - Question: can a paired Mac write outside `Download/Telun` or overwrite anything? Limits 1,000
     files / 4 GB (product decision still open).
2. **Mac notch bulk Open** (`NotchOverview.swift` `ReceivedFileActions.open`, `RecentFiles.canOpen`):
   up to 20 files, each quarantined and not code. Widening the single-file rule.
3. **Add received photos and videos to Photos** (`Pairing.swift` `notifyReceivedFile`,
   `PhotosImport.swift`): add-only access; data may then sync to iCloud by the user's choice.
4. **Camera pill as a drop target** (`CameraRingOverlay.kt` `onDrag` / `drop`): reads URIs other apps
   drop without an Activity's drag permission (only what the source lets anyone read); sends to the
   chosen Mac or queues. The ring's accessibility service now receives `TYPE_WINDOW_STATE_CHANGED`
   (package names only) to ignore launcher drags.
5. **Android Received screen** (`features/files/android/ReceivedActivity.kt`, `ReceivedFileActions.kt`):
   APK confirm then the system installer (no install permission asked); Delete via MediaStore
   (`createDeleteRequest` for files Telun doesn't own); "Open documents in Google apps" sets a target
   package; multi-file Share and Save to….
6. **Suggested file in the notch** (`features/files/macos/SuggestedFile.swift`): walks Desktop,
   Documents, Downloads and iCloud Drive (names and dates only, stays on the Mac); reads the frontmost
   window's `AXDocument` only when Accessibility is already granted; exports Pages/Numbers/Keynote
   through `osascript` (Automation consent) into a temp folder that is not cleaned up yet.
7. **Copy on the Mac** puts received file URLs on the pasteboard (Telun never sends the Mac clipboard
   on its own; confirm).
8. **Offline-share queue** (`FileOutbox.kt`): F4 from the 2026-11-22 code review (a reused device id
   after Forget) was suggested for security-reviewer.
9. **Webcam POC** (`features/screen-share/android/CameraStreamManager.kt`, `WebcamService.kt`, Mac
   `Pairing.swift` `showWebcamWindow`, `VideoChannelController.onVideoOffer`): the phone's camera over
   the existing encrypted video channel; new `FOREGROUND_SERVICE_CAMERA` permission; started from a tap
   on the phone only. The design's "Start without asking" (Mac turns the camera on with no tap) is
   not built and must be reviewed before it is.
   Full step 1 (2026-11-23) adds three encrypted session kinds, routed Mac only, never over BLE:
   `webcam.request` (Mac → phone; only shows a notification, the camera starts after the user taps
   Start), `webcam.control` (stop / pause / resume / lens, acts only on a running webcam) and
   `webcam.state` (phone → Mac; bounded strings). Also: battery/heat/call guards and
   `TelephonyCallback` while the webcam runs. Step 2 (a camera other Mac apps see) needs the paid
   Apple Developer Program for the system-extension entitlement; not started.

### Review results 2026-11-23 (code-reviewer + security-reviewer, one pass)

Verdict of both: merge to main after fixes. Fixed the same night (uncommitted at writing):
- **W1 (High) webcam to a Mac the user did not choose**: a request is bound to its Mac and expires
  (2 min); cleared on that Mac's session end and on a route change; Start refuses a request that is not
  the routed Mac's; the Mac accepts a `camera` offer only when it asked or has Labs ▸ Webcam on.
- **W2 (sec) the Mac could lift the user's or a call's pause**: pauses remember who made them.
- **W2/W5 (code) Mac button stuck on Stop, early timeout**: reset on session end and route change; a
  generation per request.
- **W3/W4 (code)** camera thread joined on finish; a second Start no longer stops the running service;
  Android taking the camera ends the webcam.
- **W3 (sec)** only the Start button starts the camera (not the notification body); 30 s cooldown
  after Not now.
- **D1** the camera pill takes only other apps' `content://` URIs (never `file://`, never Telun's own
  provider); **D2** the drag label is no longer logged.
- **X1 (outside the backlog, also on main)** `SmbPocActivity` / `SmbPocService` were exported with
  repo credentials: now `exported="false"`. Delete the SMB POC before launch.
- **F1 (code)** a folder goes 8 transfers at a time; **F1-a/F1-b** folder names reserved per batch and
  dropped with the session; **Q1** `FileOutbox.clear` synchronized; router: a missing message id is
  ignored (as before), the unused any-peer mode removed.
- **S1** leftover zips and iWork exports are removed at launch.

Still open:
- Before launch: delete temp copies right after the transfer (not only at launch); AX call timeout in
  the suggested file (`AXUIElementSetMessagingTimeout`); bulk Open blocklist → allowlist of document
  and media types; Google apps `setPackage` without a
  signing-certificate check; outbox keyed by the pin fingerprint instead of the device id (Q1 rest);
  router handlers get the checked session instead of re-reading `activeSession` (R1).
- Decided 2026-11-23 and done: a received folder stops at 5 GB (Settings ▸ General: 1/5/10/25 GB or no
  limit; the rest of the batch is cancelled); Photos takes only HEIC/HEIF/JPEG/PNG/GIF/WebP/DNG and
  MOV/MP4/M4V.
- Product decisions: stop or pause the webcam when the phone locks; whether the suggested-file walk may trigger new macOS privacy prompts (S1 code).
- Tests missing: webcam request lifecycle (stale request + route change), Mac webcam reset; HW: Start
  twice then background, a 500-file folder.
