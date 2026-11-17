# HW — BLE control plane on real hardware (2026-11-17)

Gate: small control and state messages of existing features (notifications,
calls, clipboard, battery, find, telemetry) keep working over the
authenticated BLE link when the phone has no Wi-Fi, and the UI keeps showing
the phone as connected. Large data stays TCP-only.

Builds:
- Mac: `feature/multi-device` at `04c73cb`, debug build.
- Android: same commit, debug APK via adb.

## Hardware

| Device | deviceId | Notes |
|---|---|---|
| MacBook Air M4 (Mac16,13), macOS 27.0.1 | `ff185f1a…` | Mac Wi-Fi on for the whole test |
| Samsung Galaxy S23 Ultra (SM-S918B), Android API 37 | `25b15cab…` | Wi-Fi and Bluetooth toggled with `adb shell cmd wifi` and `adb shell cmd bluetooth_manager` |

Logs: Mac stdout and stderr captured to a file, Android logcat and
`files/diagnostics/*.jsonl` (via `run-as`), screenshots on both sides.

## Results

| # | Check | Expected | Observed | Result |
|---|---|---|---|---|
| 1 | TCP → BLE (phone Wi-Fi off) | phone card stays connected, with a BLE note | TCP heartbeat timeout after 31 s. The link authenticated within 4 s of app start. Phone card: "Connected over Bluetooth", Mac battery, note that Wi-Fi is needed for everything else | PASS |
| 2 | Battery, phone → Mac | new level shown on the Mac | 33 % shown on the Mac (the BLE receive path logs nothing, so this was checked visually) | PASS |
| 3 | Telemetry over BLE | refresh about every 15 s, no data loss | CPU and temperature received every 15 s | PASS |
| 4 | Notification over BLE | arrives on the Mac | `notification received package=com.android.shell` | PASS |
| 5 | Clipboard, Mac → phone | arrives on the phone | confirmed by the user | PASS |
| 6 | Clipboard, phone → Mac | arrives on the Mac | confirmed by the user | PASS |
| 7 | Ring from the Mac | phone rings | confirmed by the user | PASS |
| 8 | Wi-Fi-only feature (file send) | "connect to Wi-Fi" alert | confirmed by the user | PASS |
| 9 | BLE → TCP (phone Wi-Fi on) | session returns; queued state is delivered | session after 7 s. Battery and notifications were delivered at once | PASS |
| 10 | Wi-Fi off/on ×3 | no stuck state, no duplicate sessions | 3 sessions (up after 5, 28 and 12 s). BLE telemetry still flowing after the last off | PASS (note 1) |
| 11 | Phone Bluetooth off/on, phone Wi-Fi off | phone shows "looking for Mac" while off; link returns | "Looking for your Mac" while off. Link re-authenticated about 8 s after Bluetooth on | PASS |
| 12 | Incoming call over BLE, headphones on both Mac and phone, Spotify playing | Mac call card, Answer and Hang Up work | all worked, confirmed by the user | PASS (note 2) |

Notes:
1. In two of the three cycles the Mac log showed no `CONNECTION lost: wasConnected=true` within 60 s of Wi-Fi off. The session still ended and BLE took over. Check how the Mac logs a TCP loss when the phone drops Wi-Fi.
2. After a call is answered, the Mac card has no in-call controls (mute microphone etc.). Not implemented now; recorded as a gap.

## Defects found

| # | Defect | Effect | Proposed fix |
|---|---|---|---|
| D1 (FIXED, see below) | `LinkCapabilities` is held in memory only, on both platforms (Android also `RememberedNotificationMacs`). | After an app restart while only BLE is up, nothing goes phone → Mac (notifications, battery). Mac → phone telemetry still worked and the UI still says notifications and battery work. Recovered once a TCP session ran again. | Persist the last-session capabilities per device. Clear them on Forget. |
| D2 | The Nearby devices permission (`BLUETOOTH_ADVERTISE`/`BLUETOOTH_CONNECT`) was missing after the rollback reinstall. | BLE did not start (`ble unavailable: missing_permission`). The phone showed the Mac as disconnected and the app did not ask for the permission. Granting it did not start BLE until the app restarted. | Surface the missing permission in the app. Start BLE when the permission is granted. |

## D1 fix (2026-11-17, uncommitted)

- `LinkCapabilities` on both platforms is persisted in the existing settings storage:
  - Android: `SharedPreferences` key `link.<deviceId>.capabilities`.
  - Mac: `UserDefaults` key `settings.link.<deviceID>.capabilities`.
  - The value is JSON `{"v":1,"features":{...}}`.
- At load, a record of a device that is no longer trusted, or one that does not decode, is dropped.
- Forget and QR replacement remove the record (`resetDeviceState` → `forget`).
- Android notifications over the link use the persisted capabilities
  (`FeatureApplicability` for `NOTIFICATION_MIRROR`). `RememberedNotificationMacs` is removed.
- The BLE note on both cards promises features only once the capabilities are known. Otherwise it
  asks to join the same Wi-Fi once.
- Not changed: handshake, pairing, identity, crypto, message kinds.
- Tests: Android 841/0, Mac 844/0 (6 new on each platform).

HW re-test after the fix:

| Check | Observed | Result |
| --- | --- | --- |
| First TCP session stores the capabilities | record present on both sides right after `PAIRING verified` | PASS |
| Android app restart while BLE-only | notification target chosen over the link at once. Battery sent, notification received on the Mac | PASS |
| Mac app restart while BLE-only (no session at all) | the phone's notification reconciliation and a new notification were received over BLE (before the fix: `not_offered`) | PASS |
| TCP back after the BLE-only tests | session in 4 s | PASS |

Not re-tested on hardware:
- Forget, and a feature turned off over TCP. Both are covered by unit tests.
- Phone telemetry on the Mac after the Mac restart: it is sampled only while the panel is open, and the panel was closed.

## D3: dismissals from the Mac over BLE (2026-11-17, uncommitted)

Found while testing the D1 fix: with only the BLE link up, a notification dismissed or cleared on the
Mac never reached the phone. The phone's next sync then brought it back on the Mac.
`notifications.dismiss`/`.dismissMany` were TCP-only by design, and Clear All detection ran only on a
session heartbeat.

Fix:
- `notifications.dismiss` and `.dismissMany` are added to the Mac → phone BLE table on both platforms.
- Mac: dismiss and Clear All go through `send(to:)` (the session, else the link) when the phone took
  notifications in its last session and this Mac grants them. Clear All parts are bounded to one BLE
  message.
- Clear All detection runs on its own 10 s beat while only BLE-linked notification phones exist.
- Phone: link handler with the TCP checks (grant and target Mac).
- Tests: Android 841/0, Mac 845/0.

| Check (phone Wi-Fi off) | Observed | Result |
| --- | --- | --- |
| Dismiss one notification on the Mac (×) | phone: `notification dismiss over BLE`, gone from the phone | PASS |
| Clear All of the Bridgey group on the Mac | Mac: `clear_all detected dismissing=9`; phone: `dismissMany over BLE received=9 dismissed=9` | PASS |
| Wi-Fi back on, TCP resync | `reconcile delivered=0 removed=0`: nothing came back | PASS |

## Security review (D1 + D3, 2026-11-17)

security-reviewer: **PASS, APPROVE / NO BLOCKERS**. Scope: the D1+D3 diff vs `04c73cb`; handshake,
ChannelSecurity, P3 and QR were out of scope.

- **L1 (Low), fixed:** on Android a late `features.update` of a session ended by a QR identity
  replacement could persist a record after the replacement's reset.
  - Fix: `LinkCapabilities.recordIf` records only while the session is still registered
    (`peers.contains`), under the same lock as `forget`.
  - Unit test added. Android tests: 842/0.
- **I4 (doc), fixed:** the "Eligibility" paragraph in `docs/protocol.md` now covers persistence, QR
  replacement and pruning.
- Info notes:
  - A tampered settings store cannot widen authorization: every use still needs the authenticated
    link and the local grant.
  - The Mac's TCP and BLE send gates are equivalent.
  - The BLE receive path ignores invalid input and does not fail a session.

## D2 and release enablement (2026-11-17)

**D2:** without "Nearby devices", BLE no longer fails silently.
- The app shows a "Nearby devices — Allow" card in Services.
- A grant starts BLE at once, through the existing `startBle()` path, without a restart.
- `BlePermissionWatch` reports only the change from missing to granted, and `startBle()` does nothing
  when the GATT server is already up.
- Returning from Settings is handled in `onResume`.
- Once Android stops showing the dialog, the card opens the app's settings.

**Release enablement:**
- The Bluetooth permissions moved from the debug manifest to the main manifest.
- Android no longer limits BLE to debuggable builds.
- The BLE flag is on by default on both platforms.
- The Mac Bluetooth usage text describes the real use.
- Pairing, trust, crypto, `PeerDelivery` and the BLE protocol are unchanged.

| Check (release build, test-signed with the local debug key) | Observed | Result |
| --- | --- | --- |
| Release manifest | `BLUETOOTH_ADVERTISE`/`_CONNECT` (+ legacy maxSdk 30) present; not debuggable | PASS |
| Permission revoked, app opened | "Nearby devices — Allow" card shown | PASS |
| Allow, then grant | same process (pid 18442 before and after); `ADV_SET_START` at once; card gone | PASS |
| Mac with no BLE defaults key (default on) | BLE link up | PASS |
| Phone Wi-Fi off (release) | TCP lost; notification received on the Mac over BLE; TCP back, sync `delivered=0 removed=0` | PASS |

Not re-run on the release build (all PASS earlier on debug builds with the same code):
- Mac dismiss and Clear All over BLE,
- clipboard,
- Ring,
- the "don't ask again" → Settings path.

Tests: Android 846/0 (`ManifestPermissionsTest` now lists the BLE permissions), Mac 845/0.

## Known limitations (unchanged)

- Answer with speaker on carrier calls cannot be done from Bridgey: Telecom
  overrides the route. See `docs/hfp-handsfree-spike.md`.
- In-call controls on the Mac (mute etc.) are missing (note 2).

## Not covered

- Mac app restart while only BLE is up (expected to hit D1 on the Mac side).
- Long BLE-only run (more than 1 hour) and overnight behaviour.
- Second Mac with BLE.
