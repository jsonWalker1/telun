# Diagnostics

Cross-cutting, exportable diagnostics **without private content**: categories, events and
outcomes (e.g. `transport/disconnected/reconnecting`), never message payloads, notification text
or clipboard content. Diagnostics may read everything and own nothing.

## Code today
`android/TelunDiagnostics.kt`, `macos/TelunDiagnostics.swift` (export from the macOS menu /
Android settings). Tests: `tests/macos/TelunDiagnosticsTests.swift`,
`tests/android/TelunDiagnosticsTest.kt`. Layout: `diagnostics/<platform>` and
`diagnostics/tests/<platform>`, compiled through the explicit domain lists in `Package.swift` and
`android/app/build.gradle.kts`. `TelunLog` (macOS discovery log) is still in `Discovery.swift`.

Logging rules: device ids are logged as 8-character prefixes; notification and clipboard content
must not appear in logs that leave the device.

## Connectivity diagnostics (export schema 2)
`android/LinkDiagnostics.kt`, `macos/LinkDiagnostics.swift` (tests `tests/*/LinkDiagnostics*`).
Diagnostics only: nothing here changes how connections, reconnects or listeners behave.

- **Reasons** (same tokens on both platforms): `heartbeat`, `network_lost`, `host_unreachable`,
  `network_unreachable`, `connection_refused`, `connect_timeout`, `peer_closed`,
  `read_write_error`, `handshake_timeout`, `protocol_error`, `auth_error`, `local_error`,
  `unknown`. A reason is recorded only where the code proves it; otherwise `unknown`.
- **Outages** (`LinkOutageTracker`, trusted peers only): an outage opens when a session is lost
  or a connect fails while none is open, counts failed connects, and closes on the next
  authenticated session - never while another session of that peer is connected.
- **Events**: `link/outage_started` (reason), `link/connect_failed` (result; the first failure,
  a changed result and every tenth repeat), `link/recovered` (`durationMs`, `attempts`),
  `link/listener_down`, `net/default_lost` (Android; was `net/link_changed`), `feature/resync_requested` (was `feature/resynced`)
  (Android: notifications / media). Events may carry `peer` (8-character prefix), `durationMs`,
  `attempts`.
- **Export** adds `peers[]`: `peer`, `state`, `lastReceivedAgeMs`, `reconnectAttempts`,
  `lastDisconnect {reason, at}`, `lastConnect {result|ok, at}`, `openOutage`, `lastOutage`.
  Times are epoch milliseconds. Schema-1 fields are unchanged.
- **Persistence**: one summary per peer (SharedPreferences `telun.diagnostics` / UserDefaults
  `diagnostics.outage.*`), saved when an outage opens, on each failure and on recovery; removed
  on forget. An outage still open when the process ended is reported as `app_restarted`; if the
  peer fails again before it connects, that outage continues with `restartedDuringOutage`.
  No addresses, BSSIDs or content are stored. Not covered yet: macOS path/wake events, Android
  link-property changes; pausing Telun does not close an open outage.

## Retry policy shadow mode (R3a)
`android/RetryShadow.kt`, `macos/RetryShadow.swift` (tests `tests/*/RetryShadow*`). A candidate
retry policy (`ShadowRetryPolicy.step`, a pure function) is fed from the real connection paths and
only **predicts**: no verdict is read back, so attempts, timing, cancellation and counters are
unchanged. Two candidates run side by side (`l5`, `l10`: failures in a burst before deferring).

- **Classes**: `unreachable` (timeout, host/network unreachable), `refused`, `identity_mismatch`
  (only a confirmed pinned-key mismatch), `auth_unclear`, `protocol`, `local` (never counted
  against the peer), `unknown`.
- **Modes**: `idle` → `burst` → `deferred` (probe every 5 min for the first hour, then 15 min,
  ±20 % jitter; a significant event resumes a mini-burst of 3, coalesced within 30 s) or
  `blocked` (identity mismatch; only a user request resumes). Reset only on ACTIVE: an
  authenticated session plus the first message after authentication.
- **Triggers observed**: app start, presence change, session lost, backoff, user, and (Android
  only) a Wi-Fi default network. Not observed yet: macOS network path, wake, app foreground.
- **Events**: `shadow/l5_deferred|blocked|resumed|reset` (and `l10_…`) only on mode changes.
  **Export** adds `retryShadow`: per peer `actual` (attempts by trigger, failures by class,
  time to ACTIVE) and `predicted` per candidate (`wouldAllow`, `wouldDefer`, transitions, time
  deferred, `estimateIfEnforced`), plus totals of diagnostic events and persistent writes.
- **Persistence**: shadow mode per peer and candidate (`telun.diagnostics` `shadow.*` /
  UserDefaults `diagnostics.shadow.*`), written only on mode changes; removed on forget.
- **Attempt journal** (`retryShadow.peers[].recentAttempts`, last 50 per peer, in memory only):
  per real outgoing attempt `n`, `trigger`, `startedAt`/`endedAt`, monotonic `durationMs`,
  `endpoint` kind / index / count, `network` (Android: default network, Wi-Fi available, endpoint
  in the Wi-Fi subnet; macOS: unknown), `route` (Android: the socket's local address matched to a
  known network - `socket_local_address` / `connect_error_local_address`; macOS: the
  `NWConnection.currentPath` interface type - `connected_path` / `attempt_path`; otherwise
  `unknown`), stages (`transportMs`, `authenticatedMs`, `activeMs`), `result` (`active`, `failed`,
  `superseded`, `ended_without_traffic`, `ended`, or `pending` while nothing final was observed),
  `failure`/`reason`, `session` (8-hex SHA-256 pseudonym of the shared sessionId - equal on both
  peers) and `predicted` l5/l10 verdicts. Categories only: no addresses, hostnames or ids.

## Persistent diagnostics V1 (export schema 3)
`android/DiagnosticLog.kt`, `macos/DiagnosticLog.swift` (tests `tests/*/DiagnosticLog*`). Every
event recorded through `TelunDiagnostics` is also appended to local JSONL files. Diagnostics
only: nothing here changes connections, reconnects, retry policy or the wire protocol.

- **Location**: Android `files/diagnostics/` in the app's private storage; macOS
  `~/Library/Application Support/Telun/Diagnostics/`. Never uploaded anywhere.
- **Channels and limits**: `events.jsonl` (+ `events.1..3.jsonl`, 4 x 200 KB: every event) and
  `incidents.jsonl` (+ `incidents.1.jsonl`, 2 x 100 KB: categories `app`, `link`, `net`, `power`,
  `heartbeat`, `session`, `diagnostics` only, except the per-attempt `session/ended_before_auth`,
  so an incident outlives the busier timeline). At most
  ~1 MB per device. A file is rotated before a line would exceed its size; the oldest file is
  deleted. The export reports `olderEventsMayBeDiscarded` once a ring is full. A rotation that
  fails part-way latches (`rotationFailed`): no further rotation, so a failing disk can never
  delete more history; new lines are counted as write errors.
- **Writing**: one background writer (Android: single thread; macOS: serial queue) fed by a
  bounded queue of 1,000 lines: callers never wait for the disk; a full queue drops the line
  (`droppedThisRun`); a write error is counted (`writeErrorsThisRun`, `lastWriteError`), recorded
  once as `diagnostics/store_error` and never thrown. Lines are complete JSON objects; a line torn
  by a crash is terminated on the next start and skipped on read (`corruptLinesSkipped`).
- **Line**: `v`, `ts` (UTC), `mono` (monotonic ms incl. sleep - comparable within one run only),
  `run` (8-hex id of the process run), `seq` (order within the run), `cat`, `ev`, `out`, `kind`
  (`observed`, or `prediction` for retry-shadow events), optional `peer` (8-char device id prefix),
  `attempt` (attempt journal number; absent = not correlated, e.g. incoming connections),
  `session` (8-hex pseudonym of the shared session id, equal on both peers), `durationMs`,
  `attempts`, `data` (categorical facts and numbers only). Every string goes through `token()`:
  a value containing an IPv4/IPv6 address or a `.local` hostname becomes `redacted`.
- **Events** (both platforms unless noted): `app/started` (`previousRun`, `previousRunEnd` =
  `stopped` / `ended_without_stop` / `no_history`), `app/stopped` (macOS termination),
  `app/paused` (Android); `net/default_available|default_lost|default_addresses_changed`
  (Android), `net/path_changed` (macOS `NWPathMonitor`, observation only); `power/screen`,
  `power/device_idle`, `power/power_save` (Android), `power/system will_sleep|did_wake` and
  `power/screen` (macOS); `connect/attempt_started|tcp_connected|tcp_failed|incoming_accepted`,
  `connect/waiting|timeout|handshake_timeout` and `transport/incoming_failed|failed` (macOS); `attempt/finished` (one line per real
  outgoing attempt: trigger, endpoint kind, route + evidence, stage times, result, failure class,
  reason) and `attempt/route` (route evidence that arrived after the result);
  `session/authenticated|active|lost|ended_before_auth|rejected|displaced|refused|handshake_timeout`;
  `heartbeat/timeout|send_failed` (`sinceLastReceivedMs`); `reconnect/scheduled` (`delayMs`) and
  `reconnect/attempt`; `feature/resync_requested` (Android sends the notification / media
  snapshot), `feature/resync_verified notifications` (macOS: a complete notification snapshot
  arrived and was reconciled on the session) and `feature/first_state_received media` (macOS: the
  first media state on the session - not proof that it answered a request). Stages are kept apart: TCP connected (`connect/tcp_connected`), authenticated
  (`session/authenticated`), active (`session/active`, first message after authentication),
  resync requested / verified. A session ended locally without reconnect (pause, forget,
  cancel) has outcome `local_close`. `protocol/session_failed` is only a protocol or
  authentication failure. A failed TCP connect is `connect/tcp_failed`, never a protocol
  error or a lost session.
- **Not logged** (volume or privacy): individual heartbeats and telemetry messages, message
  content, addresses, hostnames, SSID/BSSID. Android cannot record its own process kill
  (`ended_without_stop` on the next start is normal there).
- **Export**: `persistentLog` in the diagnostics export (Android: Settings → "Share diagnostics file";
  macOS: Settings → Diagnostics → Export Diagnostics…) with `status` (limits, files, sizes,
  dropped / errors / rotations, discarded or corrupt data), `history` (all persisted events,
  oldest first) and `incidents`. Raw files: Android debug build
  `adb exec-out run-as dev.telun.android cat files/diagnostics/events.jsonl` (also
  `events.1.jsonl` .., `incidents*.jsonl`); macOS Settings → Diagnostics → Show Diagnostics Log
  Folder, or `ditto -c -k ~/Library/Application\ Support/Telun/Diagnostics telun-diag.zip`.

## Reconnect diagnostics (discovery and reconnect decisions)
`android/ReconnectDiagnostics.kt`, `macos/ReconnectDiagnostics.swift` (tests
`tests/*/ReconnectDiagnostics*`). Observation only: nothing here decides whether to dial.

- `discovery/peer_found|peer_lost|peer_endpoints_changed` - trusted peers only (other devices
  on the network are never recorded); `data.endpointKinds` (e.g. `hostname+ipv6_link_local`) and
  `data.endpointCount`, never addresses or hostnames.
  Debounced per peer (`PresenceDebouncer`, log only): a change after 30 s quiet is written at
  once; changes within 30 s of the last written one are held until the peer is quiet for 30 s
  (at most 5 min) and written as one entry - the change itself (`data.delayedMs`) or
  `discovery/peer_flapping` (`data.changes|found|lost|endpointsChanged`, `durationMs` = span,
  `data.finalEvent` + final endpoint fields). Held entries are flushed on app stop / pause.
- `reconnect/skipped` with the reason the discovery planner does not dial a trusted peer:
  `peer_dials` (only the lower deviceId dials from discovery), `not_discovered`, `no_endpoints`,
  `backoff_pending`, `dial_in_flight` (Android), `handshake_in_progress`, `not_listening`
  (Android, listener not running), `session_exists` / `not_trusted` (macOS backoff timer). The
  reason mirrors `ReconnectPlanner.discoveryDialTargets` exactly (tested over every input
  combination) and is recorded only when a peer's reason changes (`data.trigger`,
  `data.reconnectAttempts`); a dial resets it, `connected` is never recorded.
- `reconnect/stopped no_known_endpoint` (macOS): the backoff found no endpoint, so nothing retries
  this peer until discovery sees it again.
- `reconnect/scheduled` (`delayMs`, `attempts`) is unchanged. `discovery/*`, `reconnect/skipped`
  and `reconnect/stopped` also go to the incidents channel.
- `data.endpointsHash` (macOS, on `discovery/peer_found|peer_endpoints_changed`): 8-hex SHA-256 of
  the advertised hosts - shows that a peer came back under a new mDNS hostname, never the name.
- `reconnect/endpoint_refresh` (macOS): our own dial ended before TCP connected and will be
  retried, so discovery re-resolves the peer's service (Android picks a new random mDNS hostname
  after a network change while the service name stays, and NetServiceBrowser reports nothing).
  `connect/timeout` and `endpoint_refresh` carry `data.nwState`, the last NWConnection state.
- `reconnect/fallback_armed|fallback_dial|fallback_skipped` (macOS, PEER_DIALS FALLBACK): a trusted
  peer we discover but must not dial (`peer_dials`, it has the lower deviceId) gets one grace timer
  (`peerDialsFallbackGrace` = the backoff cap 30 s + 5 s). If it is still sessionless with nothing in
  flight when the timer fires, we dial it once (`fallback_dial peer_dials_grace_expired`); a failure
  continues through the existing backoff. Otherwise `fallback_skipped` with the reason it no longer
  applies (`connected`, `handshake_in_progress`, `backoff_pending`, `not_discovered`, ...).


## Report diagnostics (2026-12-26, REL-27)
Added so that a report from a user can be read without adb. Categories and numbers only; no addresses, SSID, BSSID or content.

- **App state** (`AppStateSnapshot`, both platforms) on `session/lost`, `session/ended_before_auth`, `heartbeat/timeout` and `app/started`.
  Android: `importance` (foreground / foreground_service / visible / service / cached), `batteryExempt`, `doze`, `powerSave`,
  `standbyBucket`, `notificationsEnabled`. macOS: `lowPowerMode`, `thermal`, `processUptimeMs`.
- **Who went quiet first** (Android): `sinceLastSentMs` next to `sinceLastReceivedMs`, and `processUptimeMs`. macOS does not record the last send yet.
- **Start event**: Android `manufacturer`, `model`, `osRelease`, `buildSha`, `locale`, `previousExit` (system exit reason of the previous
  process: `low_memory`, `user_requested`, `crash`, `signaled`, ...); macOS `model`, `osVersion`, `buildSha` (Info.plist `TelunBuildSha`,
  written by `build-app.sh`), `locale`.
- **Dial failures** (`tls/dial_failed`, `tls/pairing_dial_failed`, Android): `stage` (tcp / tls / alpn / facts), `family`
  (ipv4 / ipv6 / ipv6_link_local / hostname), `durationMs`, `timeout`.
- **Wi-Fi context** (Android, on `connect/attempt_started`, `tls/attempt_ended`, `session/lost`, `heartbeat/timeout`): `wifi`, `wifiBand`
  (2.4 / 5 / 6), `wifiSignal` (strong / medium / weak), `validated`. Roaming between access points on one SSID is not detected (no BSSID).
- **Attempt number**: `connect/attempt_started` carries `n` (consecutive reconnect attempts of that peer).
- **Discovery candidates** (Android): `discovery/candidates` with `adverts`, `sharingEndpoint` (adverts that point at one address and
  port: old registrations of a reset device), `endpoints`; written only when the numbers change.
