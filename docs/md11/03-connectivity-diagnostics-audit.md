# MD-11 / 03 — Connectivity Diagnostics Audit (before Diagnostics V1)

Read-only, 2026-10-12, base `a568282`. Basis for Diagnostics V1 (see `POC_LOG.md` entry 0).

## A. What existed
1. **System log** (logcat / `NSLog`): detailed but free text (exception classes like
   `SocketTimeoutException`, `EHOSTUNREACH`); `NSLog` is `<private>` in the unified log on the work Mac.
2. **`BridgeyDiagnostics`** (`diagnostics/android/BridgeyDiagnostics.kt`,
   `diagnostics/macos/BridgeyDiagnostics.swift`): 200-event in-memory ring buffer of
   category/event/outcome; manual export (Android settings, macOS "Export Diagnostics…"); no peer
   id, reason or duration; lost on restart.
3. Everything else (last communication, attempts, phase) only as in-memory variables.

## B. Per platform
| Area | Android | macOS |
|---|---|---|
| Network | default-network `onLost` closes sessions; NSD logs "network available" | nothing |
| Discovery | `presence` snapshot without timestamps; directory states only OFFLINE/CONNECTING/VERIFYING/CONNECTED | same |
| Transport | log `CONNECT failed <class>: <msg>`, "stream ended", read-loop exception; diagnostics only `connection_started`, `transport/disconnected`, `protocol/session_failed` | log `TRANSPORT connection failed error=<NWError>`; similar diagnostics + `local_network_denied` |
| Heartbeat | `lastReceivedAtMillis`, `heartbeatSupported` in memory; no last-ping time, no RTT | same; no fallback |
| Session | reason only as log text; `lastSeen` persisted at connect; auth vs transport vs protocol only by log text | same |
| Reconnect | `reconnectAttempts` in memory; diagnostics `reconnect/scheduled`, `reconnect/attempt` only | same |
| Features | logs for notifications/media targets; transfer diagnostics; Photo Sync none | logs; notification/transfer diagnostics |

## C. Missing information (then)
Network snapshot at outage start; per-peer `lastDiscoveredAt`; structured connect result and
disconnect reason; ping/pong timing; outage start/end/duration/attempts/result; repeated-failure
detection; feature resync time; "transport up, feature stuck"; persistence across restart;
listener down events.

## D. Proposed minimal model (implemented as Diagnostics V1)
- **Instant per-peer state** (export): phase, `lastReceivedAgeMs`, `lastDiscoveredAt`, attempts,
  open outage, last disconnect, last connect result.
- **Structured events** (schema 2, optional `peer`): `link/outage_started`, `link/connect_failed`
  (1st, change, every 10th), `link/recovered` (`durationMs`, `attempts`), `link/listener_down`,
  `net/path_changed` / `net/link_changed`, `feature/resynced`.
- **Long-term:** only the last outage summary per peer, persisted (SharedPreferences / UserDefaults).
- **Classifiers** as pure functions shared in meaning across platforms. No IPs, BSSIDs or content.

## E–F. Plan & tests (as proposed)
1 classifiers + outage events; 2 per-peer export + `peer` field; 3 persisted last outage;
4 logging-only listener / Mac path & wake / Android link changes; 5 feature resync events.
Tests: unit (classification, outage state machine, export), loopback integration (refused,
timeout, peer closed, heartbeat, recovery duration), hardware (Wi-Fi off/on, roam, kill Mac app,
`pmset sleepnow`, two instances on M4, outage + app restart).
