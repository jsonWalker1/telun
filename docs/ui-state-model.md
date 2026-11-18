# UI state model (roadmap phase 2)

Approved 2026-11-17. The state model sits between today's core and the UI on both platforms. Phase 2 in
[roadmap.md](roadmap.md).

```text
core (Pairing / PairingCoordinator, transport, features)
  → CoreReadPort (getters the UI uses today)
  → AppStateProjector (pure function)
  → AppState (immutable snapshot)  → UI
UI → AppActions → today's core methods, 1:1
```

The model reflects what the core already computes. It owns no pairing, crypto, handshake or transport
logic and makes no routing decisions; it is not a second core. The new core (phase 4) fills the same
model later.

## Shared concepts

| Part | Role |
|---|---|
| `AppState` | Immutable value with everything the UI shows |
| `AppStateProjector` | Pure `CoreSnapshot → AppState`; no I/O, no timers; unit-tested. Logic that today lives in views (`DeviceList.items`, eligibility, header subtitle, menu bar symbol, battery/telemetry choice) moves here. |
| `CoreReadPort` | The getters the UI uses today. Mac: an extension of `PairingCoordinator` in a new file. Android: an adapter. The core classes' bodies are not changed. |
| `AppStateStore` | Mac: `ObservableObject` with one `@Published state`. Android: `StateFlow<AppState>`. Recomputes on core change, coalesced; publishes only a changed snapshot. |
| `AppActions` | Narrow command interface; a thin adapter calling today's core methods. Actions return nothing; their result shows up as a state change. |

Shared vocabulary:
- `DeviceState`
- `Trust`: trusted, blocked, forgottenThere, identityLostThere, plus `canRepair`
- `Connection`: session (ok / stale / suspect), bluetoothOnly, connecting, offline
- `FeatureAvailability`: available, needsWiFi, turnedOff, notOffered
- `Metric<T>`: off, waiting, value
- `Notice`: one-off messages
- `Attention`: what waits on the user

Refresh:
- The Mac's reachability lines are time-based: the store ticks every 5 s while the panel is visible
  (today a `TimelineView` in the card).
- Telemetry still samples only while the panel is open: `panelVisible(id)` (today `showTelemetry`) stays
  an explicit action.

## AppState (both platforms)

| Field | Content |
|---|---|
| `localIdentity` | ok, or recovery needed (Mac `identityRecovery`, Android `identityLost`) |
| `pairingFlow` | idle, connecting(name), verification(name, code), failed(message) |
| `qr` | QR pairing phase, compare code, repair target |
| `devices` | `DeviceState` per device, connected and needing attention, in today's order |
| `attention` | devices to pair again, devices still paired there |
| `nearby` | untrusted discovered peers |
| `notifications` | Mac: permission, history |
| `permissions` | Android: OS permissions; written by the activity, not owned by the core |
| `transfers` | file transfer rows |
| `call` | Mac: remote call, Mac ringing; Android: phone ringing |
| `notices` | clipboard, ping, call, file status; media unreachable; Android: Wi-Fi required, screen share request |
| `summary` | menu bar symbol and header subtitle |
| `bluetooth` | Mac: BLE transport state; Android: Nearby devices permission |

`DeviceState` holds:
- `id`, `name`, `platform`, `kind`
- `trust`, `canRepair`
- `connection`
- `transportLines`: today's `DeviceConnectionStatus`; Mac only, null on Android for now
- `isRouted`
- `battery`, `storage`, `memory`, `cpu`, `temperature`, each a `Metric`
- `features`: per-device feature to `FeatureAvailability`
- `ringing`
- `bluetoothNote`

Legacy single-peer state (remote call, call status, active file transfer) is attributed to the routed
device by the projector, not by the view.

## Mapping from today's members

| Today (Mac / Android) | → AppState |
|---|---|
| `identityRecovery` / `identityLost` | `localIdentity` |
| `state` (without connected) | `pairingFlow` |
| `qrPhase`, `qrCompareCode`, `qrRepairTargetName` / `qrState` | `qr` |
| `deviceDirectory` + blocked, forgotten-there, identity-lost sets | `devices[].trust` |
| `canRepair` | `devices[].canRepair` |
| directory connection + kept-without-session / BLE-linked + `sessionSuspect` | `devices[].connection` |
| `connectionStatus(for:)` | `devices[].transportLines` |
| `isTelemetryAvailable` + `telemetry[id]` | `devices[]` metrics |
| `targets`, `shownOnCard`, `requireNetwork` (query part), `isFeatureAvailable` / `remoteFeatures` | `devices[].features` |
| `find.isRinging` / `remoteRinging` | `devices[].ringing` |
| `linkCapabilitiesKnown` → `bluetoothOnlyNote` | `devices[].bluetoothNote` |
| `devicesToPairAgain`, `stillPairedThere` | `attention` |
| `notificationsAuthorized`, `notificationPermissionDetermined`, `notificationHistory` | `notifications` |
| `fileTransfers`, `fileTransferActive` | `transfers` |
| `remoteCall`, `macRinging` / `phoneRinging` | `call` |
| `clipboardStatus`, `pingStatus`, `callStatus`, `mediaUnreachable` / `wifiRequired`, `remoteScreenShareRequest` | `notices` |

## Actions

- Per device:
  - `perform(DeviceCommand, deviceID)` with clipboard, sendFiles, ring, stopRing, ping,
    callFromClipboard, linkToPhone, screenShare, disconnect.
  - `requireNetwork`'s Wi-Fi alert stays inside the adapter.
- Pairing:
  - pair, confirm, cancel, forget, repair, `showQrPairing`, QR actions, `dismissPairAgain`,
    `resetIdentity`.
  - Android: start, restart and close the QR scan, confirm a QR replacement.
- Other:
  - call action, stop local ringing,
  - enable or refresh notifications, clear notification history,
  - `panelVisible`, show file transfers, diagnostics, rename the device, call-app visibility.
  - Android: send a file or text, cancel or retry a transfer, `blePermissionsChanged`, clear the
    screen share request.

Feature sub-objects (media remote and controller, quick actions, shortcuts, call apps, notification
actions) are handed to their views directly as their own objects, not through `pairing`.

## Not in the model

- **Keys and identity:** keys, fingerprints, pins, identity objects, trust registry records.
- **Session and transport:** session objects, `ChannelSecurity`, handshake, `HandshakeGate`, nonces,
  message ids, replay caches.
- **QR:** secrets and payloads. Only the phase and the code shown to the user are in the model.
- **BLE internals:** raw `PeerReachability`, `LinkCapabilities` maps, GATT state, admission,
  `PeerDelivery` routing.
- **Settings:** user settings stay in `BridgeySettings`. They are an input to the projector where they
  change availability.
- **Diagnostics and logs.**
- **Local UI state:** card selection, open dialogs.

## Exceptions (decided in step 3)

- **Windows the core opens itself:** the QR pairing window, file transfers and screen share on the
  Mac, and the QR pairing screen on Android. They are created by `PairingCoordinator` with a
  reference to it. Moving them would change the core's body and the QR flow, which this phase
  excludes. They move with the new core (phase 4).
- **Android OS permissions:** notification access, app notifications, media, accessibility,
  background and Nearby devices are the activity's own state, not the core's. They stay in the
  activity. There is no `OsPermissions` flow.

## Steps

| Step | Content | Estimate |
|---|---|---|
| 1 | Skeleton (state, port, projector, store); devices and connection; attention cards; summary; projector tests | 2 days |
| 2 | Features and `DeviceCommand`; `requireNetwork` parity; availability equals today's eligibility | 1 day |
| 3 | Notifications, permissions, transfers, call, QR, notices; Android `OsPermissions` | 1½ days |
| 4 | Settings through the model; views no longer get `pairing` | 1 day |

Step 4 ends with an `rg` check: no `pairing.` left in UI files, except where the store is built.

Status 2026-11-18: steps 1–4 done (`ccc4bd1`, `6fc6281`, `fe8fdcd`, step 4). The `rg` check leaves
`pairing.` only where the store, the actions and the feature objects are built (`BridgeyApp` on
both platforms) and in the QR exception (`QrPairingWindow.swift`, `QrPairingScreen.kt` and the
QR state the Android root reads). Feature objects reach the views as `FeatureSurfaces`.

Each step ends with:
- the tests,
- an HW smoke test: the phone with both Macs, plus Wi-Fi off and on for BLE.

Risks:
- `requireNetwork` is a query with a side effect. It is split only in the adapter.
- Recompute frequency on the Mac: coalesced, and an unchanged snapshot is not published.
- Android `deviceDirectory()` is not a flow: the store listens to `deviceDirectoryRevision`, like the
  UI today.
