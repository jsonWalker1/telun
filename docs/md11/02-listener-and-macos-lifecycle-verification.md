# MD-11 / 02 — Verification Pass 1: Listeners & macOS Network Lifecycle

Read-only, 2026-10-12, base `a568282`.

## A. Android listener — confirmed, high confidence (behaviour), low (frequency)
- `PairingCoordinator.start()` + `acceptConnections()` (`DeviceCore.kt`): on `IOException` from
  `accept()` on an open socket → `onFailure` sets only `failureMessage` + `refreshState()`, loop
  `break`s; `ServerSocket` stays open in `server`.
- `acceptJob` (parent coroutine) completes but is never reset; `start()` checks `acceptJob != null`
  (not `isActive`) → never restarts.
- Only recovery: user disables/enables Bridgey (`disableBridgey` → `pause()` resets; `enableBridgey`
  → `start()`) or process restart. `start()` is called only from `enableBridgey()`.
- App keeps running without a listener; NSD still advertises port 42458. Fatal only when the phone
  has the higher deviceId (only the lower id dials); the current S23 is lower than both Macs.
- When `accept()` throws on an open socket: not determinable from code (no server `soTimeout`;
  system errors like fd exhaustion). Test: `MultiDeviceCoreTest.concurrentAcceptServesSeveralPeersAtOnce`
  covers only the healthy path.
- **Next:** listener supervisor — on failure close, recreate after backoff; `start()` checks `isActive`.

## B. macOS listener — confirmed
- `startListener()` called once from `init`. `.failed` → `NSLog` only: no `cancel()`, no recreate,
  no `failureMessage`; the dead listener stays in `self.listener`. Creation error sets
  `failureMessage` but is never retried.
- Outgoing still works, incoming does not; Bonjour keeps advertising 42458.
- Multiple listeners: not within one process; **across processes yes** — a dev build next to
  `/Applications/Bridgey.app` cannot bind 42458 (likely `EADDRINUSE`, inference), only logged,
  both advertise. No tests.
- **Next:** on `.failed` cancel and recreate with backoff; report "port in use" (second instance) separately.

## C. macOS network lifecycle — confirmed absent
- No `NWPathMonitor`, `didWakeNotification`, `willSleep`, `IORegisterForSystemPower` in
  `macos/Sources`, `features/*/macos`, `platform/macos`.
- Network change: `NWConnection` goes `.failed`/`.cancelled` → `endSession` + `scheduleReconnect`;
  Bonjour not restarted.
- Sleep/wake: heartbeat via `DispatchQueue.main.asyncAfter` (DispatchTime pauses in sleep) vs
  `lastReceivedAt: Date` → first check after wake (≤10 s) expires the session; reconnect attempt
  ~1 s if counters were reset, up to 30 s if attempts failed during sleep.
- Endpoints: `scheduleReconnect` falls back to `lastEndpoints` when presence is empty; Android
  hostnames change (`Android_44IZTVGW.local` 2026-10-10 vs `Android_N4I1A4YB.local` 2026-10-11).
- **Adding only `NWPathMonitor` / `didWake` is not enough:** the handler must restart browse, cancel
  `reconnectWork`, reset backoff, dial known peers and not trust stale `lastEndpoints`; restarting
  browse empties presence (ordering needed).

## D. Smallest tests
| Risk | Unit | Integration | Hardware |
|---|---|---|---|
| Android listener | fake `ServerSocket` throwing → `onFailure` + loop ends; supervisor decision | loopback: induce failure, new client connects without process restart | debug injection + Mac reconnects |
| Mac listener | pure "listener state → action" | two `NWListener`s on one port → `.failed` detected, restart when freed | M4: run dev build and `/Applications` simultaneously |
| Mac path / wake | pure "event → plan" | manual handler invocation | `pmset sleepnow`, Mac Wi-Fi off/on, DHCP renew |

## E. Order
1. Diagnostics (per-peer reasons, listener state, Mac path/wake logging only). 2. Android listener
supervisor. 3. macOS listener supervisor. 4. Mac path/wake reaction based on step 1 data.
5. Android link-property reaction / `bindSocket` based on outage data.
