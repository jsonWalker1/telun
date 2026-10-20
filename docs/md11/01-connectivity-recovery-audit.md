# MD-11 / 01 — Connectivity & Recovery Audit (+ Competitive Benchmark)

Read-only audit, 2026-10-12, base `a568282`. Labels: **[code]** proven by implementation,
**[test]** covered by tests, **[hyp]** needs a running app / hardware, **[unknown]**.

## A. Summary
- **Works today [code]:** endless reconnect with backoff 1→2→4→…→30 s + jitter, endpoint rotation;
  heartbeat 10 s / dead after 30 s (Android also 90 s fallback without negotiated heartbeat);
  Android NSD self-heal (fresh listener cycle, retry 2/5/15/30/60 s), restart on Wi-Fi
  `onAvailable`, MulticastLock held; Android closes sessions on default-network `onLost`;
  foreground service (`connectedDevice`), `START_STICKY`, boot start, wake/Wi-Fi lock while
  connected, battery-optimisation exemption request; feature resync after a new session
  (notifications, media, telemetry, photo rescan; files interrupted, manual retry).
- **Tested [test]:** pure functions (backoff, heartbeat, network-loss debounce), `connectWithTimeout`
  on loopback, reconnect planner & endpoint rotation, session isolation, feature state after
  reconnect. **No automated test** of real network loss, IP change, sleep/wake, Doze, half-open sockets.
- **Restart-requiring paths [code]:**
  1. Android listener dies permanently after an `accept()` failure (`DeviceCore.kt` `acceptConnections`
     `break`; `start()` returns early because `acceptJob != null`).
  2. macOS `NWListener` `.failed` is only logged (`Pairing.swift` `startListener`).
  3. macOS Bonjour `didNotSearch` is only logged (`Discovery.swift`).

## B. Architecture map
- **Android:** Wi-Fi/OS → `NsdDiscoveryService` → `DeviceRegistry.presence` (endpoints by TXT `id`)
  → `ReconnectPlanner.discoveryDialTargets` (lower deviceId dials) → `dial` / `acceptConnections`
  → `handle` (read loop, handshake, heartbeat) → `PeerSessionManager` → `PeerLifecycle` → features.
- **macOS:** network → `BonjourDiscovery` (`NetServiceBrowser`) → `registry.presence` (host =
  hostname) → `connectTrustedPeersIfNeeded` (lower id) **and** `scheduleReconnect` (always, falls
  back to `lastEndpoints`) → `NWConnection` / `NWListener` → `Session` → heartbeat → `PeerLifecycle`.

| | Android | macOS |
|---|---|---|
| Network reaction | default-network `onLost` closes sessions; Wi-Fi `onAvailable` restarts NSD | none (no `NWPathMonitor`) |
| Sleep / wake | wake/Wi-Fi lock while connected | none (no `didWakeNotification`) |
| Heartbeat without support | 90 s fallback | never expires |
| Who dials after a drop | lower id only (planner) | always (`scheduleReconnect`) |
| Endpoint | first IP of `hostAddresses` | mDNS hostname |
| Discovery API | NsdManager + self-heal | `NetServiceBrowser` (deprecated, replacement `nw_browser_t`) |

## C. Layer table (L1 → application)
| Layer | Today | Detection | Recovery | Gaps |
|---|---|---|---|---|
| L1/L2 Wi-Fi | Android callbacks; Mac none | Android `onLost`/`onAvailable` (roam with same `Network` not reported) | close + NSD restart | no link-property reaction; Mac nothing |
| L3 IP | Android IP from mDNS; Mac hostname | connect error only (unclassified at the time) | endpoint rotation, backoff | no EHOSTUNREACH/timeout/refused split (added later in Diagnostics V1); stale IP until `onServiceLost` |
| L4 TCP | Android keepalive, 10 s read timeout, 5 s connect timeout; Mac default `NWConnection` | heartbeat 30 s; Android `onLost`; Mac `.failed` | `endSession` → reconnect | Mac: no connect timeout (8 s handshake only), no viability/better-path; dead listeners |
| Discovery | NSD self-heal / Bonjour | lost/remove | Android restart+retry; Mac none | Android does not dial without presence; Mac dials stale `lastEndpoints` |
| Core/session | handshake, one session per device, lower-id tie-break | handshake timeout (Android 30 s, Mac 8 s), heartbeat | reconnect, dedupe | backoff never reset by network signals; no reason / outage duration (then) |
| OS / lifecycle | FGS, boot, battery exemption | — | process stays | Mac sleep/wake ignored; heartbeat uses `DispatchTime` vs `Date` → session dropped on first tick after wake |
| Application | feature reconciliation via `PeerLifecycle` | — | resync | no "transport up but feature stuck" signal |

## D. Failure matrix (selection)
| Scenario | Current behaviour | Auto? | Priority |
|---|---|---|---|
| Wi-Fi off/on (Android) | `onLost` closes, NSD restart, planner dials | yes | — |
| Reassociation / roam with same `Network` (2026-10-11) | heartbeat after 30 s, backoff up to 30 s | yes if the network works; on 2026-10-11 it did not | **high** |
| Mac network / IP change | Mac detects nothing; phone dials old IP until mDNS update | unknown | high |
| Mac sleep / wake | session dropped on heartbeat; next attempt after backoff | yes, slowly | medium |
| Android Doze | locks only while connected; FGS | unknown | medium |
| Android listener failure | permanent | **no** | **high** |
| Mac listener `.failed` | log only | **no** | **high** |
| Mac `didNotSearch` | log only | **no** | medium |
| Half-open socket | heartbeat 30 s (Mac only with support) | yes | low |
| AP isolation / firewall | endless retry without a reason | no (can only be diagnosed) | medium |
| LAN ok, no internet | independent of internet | yes | — |

## E. Diagnostic gaps (at the time — partly closed by Diagnostics V1)
Could not tell "network down" vs "peer unreachable" vs "process problem"; discovery vs TCP
failure; per-peer disconnect reason; outage duration; attempts to success; feature recovery time.

## F. Historical hypotheses
| Hypothesis | Status |
|---|---|
| BSSID change during roaming breaks TCP | unverified; the 2026-10-11 outage followed a reassociation (`CTRL-EVENT-CONNECTED` + `ConnectivityService: BUG`), causality not proven |
| mDNS recovery depends on MulticastLock | lock is held for the app lifetime — no longer a missing mechanism |
| Doze delays heartbeat | mitigated by wake/Wi-Fi lock while connected + FGS; not re-measured |
| Backoff effectiveness | correct, but ignores network signals |
| Mac lacks path / wake reaction | confirmed |
| 2026-10-11: no Mac reachable, adb down, restart fixed it in ~9 s | undecided — both directions and adb failed (device/network level likely); restart timing may be coincidence |

## Competitive Continuity Benchmark (sources checked 2026-10-12)
- **Apple (documented):** Handoff needs Bluetooth + Wi-Fi + same Apple Account, device unlocked and
  near ([Apple](https://support.apple.com/en-us/102426)); BLE pairing out-of-band via APNs,
  AES-256-GCM advertisements, larger data over TLS on Wi-Fi ([Handoff security](https://support.apple.com/guide/security/handoff-security-secf78dbe639/web));
  AirDrop BLE + P2P Wi-Fi with TLS. Developer APIs: `NWConnection.betterPathUpdateHandler`,
  `viabilityUpdateHandler`, `NWPathMonitor`, `NSWorkspace.didWakeNotification`.
- **Microsoft (documented):** Phone Link prefers the same trusted Wi-Fi, can fall back to mobile
  data; troubleshooting asks users to disable battery optimisation and AP isolation
  ([troubleshooting](https://support.microsoft.com/en-us/windows/apps/phonelink/troubleshooting-the-phone-link)).
  APIs: `NetworkStatusChanged`, `INetworkListManagerEvents` (`SUBNET` / `LOCALNETWORK` / `INTERNET`),
  `PBT_APMRESUMEAUTOMATIC`.
- **Android / Google:** default network can change any time; a `Network` can bind sockets
  ([Android](https://developer.android.com/develop/connectivity/network-ops/reading-network-state));
  Doze suspends network and ignores wake locks except for exempt apps ([Doze](https://developer.android.com/training/monitoring-device-state/doze-standby)).
- **Not public:** internal recovery of Handoff / Universal Clipboard / AirDrop / Phone Link.
- **Top 5 for Bridgey:** (1) per-peer diagnostics + error classification; (2) listener and Bonjour
  self-restart; (3) Mac `NWPathMonitor` + wake as triggers; (4) Android link-property reaction +
  backoff reset (bindSocket only on evidence); (5) user-facing diagnosis (isolation, battery).
