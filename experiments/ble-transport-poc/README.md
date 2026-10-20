# BLE transport POC (multi-transport experiment)

Isolated proof of concept: can Bluetooth Low Energy carry authenticated Bridgey traffic next to
the network transport? **Debug builds only** (Android `debug` / `testDebug` source sets, macOS
`#if DEBUG`); release builds contain none of it. Production transport, sessions, pairing,
discovery, reconnect and the wire protocol are unchanged.

## Design

- **Roles**: phone = BLE peripheral (GATT server; advertises only the POC service UUID, no device
  name) + POC TCP server on port **42459** (production stays on 42458). Mac = BLE central + TCP
  client + test runner.
- **GATT**: service `6b2f0001-…`, RX `…0002` (Mac writes without response), TX `…0003` (phone
  notifies). Both carry one ordered byte stream of length-prefixed frames (u32 + payload), chunked
  to the ATT payload - **at most 512 bytes** (attribute limit; MTU 517 alone would allow 514 and
  corrupts the stream - measured).
- **Security** (reuses production primitives and keys, read-only): ephemeral ECDH P-256; each side
  signs the transcript with its existing identity key (AndroidKeyStore `bridgey.identity.p256.v1`,
  Mac Keychain identity) and verifies the other with the identity key it already trusts (Android
  SharedPreferences `bridgey.trust`, Mac trust registry). An unknown device is refused before
  anything else is sent. HKDF-SHA256 per transport and direction (`bridgey-poc-v1|<transport>|i2r`);
  AES-GCM, nonce = u64 counter, the 9-byte header as AAD; a frame that is not exactly the next
  counter is rejected (replay / reorder / tamper). BLE pairing/bonding is not used and grants nothing.
- **Logical peer** = deviceId, independent of the transport; every transport has its own channel.
  Operations carry an `op` id: applied once whichever transport delivers them (`duplicate`
  otherwise); keyed state carries a version and never goes back (`stale`).
- **Diagnostics**: the existing `DiagnosticLog`, in separate files - Android
  `files/diagnostics-poc/`, macOS `~/Library/Application Support/Bridgey/DiagnosticsPoc/`, category
  `poc`. Runner results: `~/Library/Application Support/Bridgey/BlePoc/results-*.json`. No
  notification content (events are synthetic), no addresses.

## Running it

```sh
# phone (debug build): Bluetooth permissions, then start
adb shell pm grant dev.bridgey.android android.permission.BLUETOOTH_ADVERTISE
adb shell pm grant dev.bridgey.android android.permission.BLUETOOTH_CONNECT
adb shell am broadcast -n dev.bridgey.android/.BlePocReceiver -a dev.bridgey.blepoc.START   # .STOP to stop
# Mac (debug build): enable, relaunch Bridgey once, allow Bluetooth when asked, then run scenarios
defaults write dev.bridgey.mac experiment.blePoc.enabled -bool true
osascript -l JavaScript -e 'ObjC.import("Foundation"); $.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately("dev.bridgey.blepoc.run", "A,B,C:200", $(), true)'
```

Scenarios: **A** BLE only, **B** BLE + TCP together, **C:<s>** one media action per second, TCP
preferred while alive, a TCP timeout retries the same operation over BLE, TCP reconnect every 3 s.
**K** keep a BLE link (auto-reconnect) until **S** (stop); **L:<s>** lifecycle soak - a BLE ping
every 5 s with the link kept, a timeline of when it was usable.

## Phase A1 hardening (2026-10-15)

- **macOS auto-reconnect** (`BlePocReconnect.swift`, `BleReconnectController`): one BLE link to the
  trusted phone; delays from the existing `reconnectDelay` (1, 2, 4 ... 30 s); a 20 s limit per
  attempt (scan + connect + subscribe + handshake); Bluetooth off cancels retries and waits, on
  resumes with one attempt; every attempt has a generation and callbacks of an older peripheral or
  attempt are ignored; after the first authentication only that peer is accepted again. Liveness
  (2 s heartbeat, 6 s silence) and `didDisconnect` both feed it.
- **Android admission** (`BlePocLimits.kt`, `PocAdmission`): at most 2 connections per transport
  (BLE, POC TCP); the newcomer is refused, established ones are never evicted. 10 s to authenticate
  (measured: ~1 s after the GATT connect, TCP 4-110 ms), then the connection is closed; a late
  authentication of an expired or replaced connection is refused (`connection_expired`); every
  timer / disconnect carries a token so it never touches a newer connection with the same key.
- **Android bounded notification queue** (`PocNotifyQueue`): 256 chunks (~128 KB); a frame is
  queued whole or refused (never truncated); `send` reports the refusal; bulk data waits for room
  (at most 5 s) instead of dropping; `queue_full` is recorded once per full episode.
- Events: `auth_started`, `authenticated`, `auth_failed`, `auth_timeout`, `connection_limit`,
  `queue_full`, `transport_disconnected` (Android); `reconnect_attempt|scheduled|succeeded|stopped`,
  `bt_unavailable|bt_available`, `connected`, `link_dead` (macOS).
- **Mac sleep** (2026-10-16): dark wakes toggle Bluetooth every ~10 s (overnight: >4,400 reconnect
  cycles). `will_sleep` suspends the controller (pending retry cancelled, running attempt stale,
  scan stopped, connections cancelled; Bluetooth changes ignored); `did_wake` resumes with one
  attempt and the existing backoff. `stop` while asleep stays final. Events `system_will_sleep`,
  `sleep_suspended`, `sleep_cleanup`, `system_did_wake`, `wake_resumed`.
- Hardware (one run): with `L:90`, stopping the phone POC → `link_dead` after 7.8 s → reconnect
  scheduled 1 s → attempt scanning → phone POC restarted → `reconnect_succeeded` 2.2 s later.


## Measured (2026-10-15, Galaxy S23 Ultra ↔ MacBook Air M4, ~1 m, phone screen on, USB-powered)

| | Result |
|---|---|
| BLE connect + authenticate | 1.7–4.8 s (scan→discover 0.08–3.4 s, connect ~0.8 s, subscribe ~0.7 s, handshake ~150 ms) |
| ATT MTU / max write | 517 / 512 bytes |
| Ping RTT (BLE), 4 runs × 30 | p50 60–61 ms, p95 62–66 ms, max ≤ 92 ms, 100 % delivered |
| Ping RTT (TCP, same time) | p50 18–24 ms, p95 110–365 ms |
| 20 notification events over BLE | 20/20 applied, all within 213–327 ms |
| 10 media actions over BLE | 10/10 applied, 56–83 ms each; the same op resent → `duplicate` |
| Payload throughput over BLE (JSON + base64 + AES-GCM framing) | download 14.0–14.5 KB/s, upload 11.9–14.8 KB/s |
| Same 20 events over BLE **and** TCP | 20 applied + 20 duplicate; TCP always arrived first |
| Versions alternating BLE/TCP | 10 applied, 10 stale (older version over slower BLE arrived later) |
| Same media op over TCP then BLE | `applied` / `duplicate` |
| C: 200 s, phone Wi-Fi off/on twice | 195/195 operations applied, versions monotonic, 0 duplicates, 0 lost; the op in flight at Wi-Fi off timed out on TCP (2.5 s) and succeeded on BLE (44 ms); 166 ops carried by BLE (p50 54 ms) |
| C: TCP back after Wi-Fi on | **not within the run**: the Mac's in-app hostname resolution stalled (`in_progress resolver`) for minutes, while a fresh process resolved the same name in 24 ms; production Mac dials failed the same way - the phone's own dials recovered production in ~4 s |
| Rejected frames (replay/reorder/tamper) in real runs | 0 |
| Notification-sent callback missing (Android) | 1 per run (worked around: 500 ms watchdog) |

Not measured / not tested: phone locked or in Doze, Mac sleep/wake, Bluetooth toggled, app restart
during a session, range limits, battery/energy, more than one central.
