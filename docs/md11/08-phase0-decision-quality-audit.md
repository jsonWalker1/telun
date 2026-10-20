# MD-11 / 08 — Health Engine Phase 0: Decision Quality Audit

Read-only, 2026-10-13, base `a568282` (+ uncommitted MD-11 work). Test results read from existing
reports dated 2026-10-12. **[K]** code, **[R]** likely risk, **[H]** needs test, **[N]** unknown.

## 1. Summary
Current decisions are reactive and simple; heartbeat, backoff reconnect and feature resync work,
but rest on weak signals (first mDNS address on Android, default network instead of LAN,
"authenticated = recovered"). Decision outcomes are not measured. The learning POC is isolated and
its benefit is simulated only. Highest value next: record decisions and outcomes (shadow mode), not learning.

## 2. Learning POC (from the repository)
| | Fact |
|---|---|
| Implementation | `LinkRecoveryLearningPoc.kt` (214 lines): `RecoveryStrategy`, `OutageKind`, `RecoveryExperience`, `attributeOutcome`, `RecoveryExperienceLog` (≤ 200, JSON), `AdaptiveRecoveryPolicy` |
| Model | Beta-Bernoulli per (context, strategy), neutral prior, 14-day half-life, LCB vs default UCB, min weighted evidence 4; SECURITY / no-network never adapted; exploration only in learning mode |
| Inputs | outage kind + network availability; **no real data** — experiences only in tests/simulation |
| Success | verified session by own dial ≤ 30 s; later = FAILED; inbound = COINCIDENTAL; else UNKNOWN |
| Tests | `LinkRecoveryLearningPocTest` 16/16 (report 2026-10-12 21:42) |
| Simulation | roaming 38 % → 95 %, 38.6 s → 7.8 s, wasted 975 → 96, 97 worse (~+3 s); Mac restarts 0 adaptations, slight exploration cost |
| Proves | safety properties, determinism, benefit **within the model** |
| Does not prove | that model parameters (3 s / 45 s discovery, 70 % stale) match reality; that discovery restart speeds up S23 recovery |
| Isolation | yes — no production references (`git grep`) |
POC-1 (`LinkRecoveryPoc.kt`): 9/9 decision tests, 4/4 loopback transport tests; isolated; needs
probe-sent time and traffic-since-connect signals.

## 3. Decision map (current line numbers)
| Step | Android | macOS |
|---|---|---|
| Network event | `networkCallback.onLost` default network (`PairingCoordinator.kt:310`), 3 s debounce, closes all identified sessions; NSD `onAvailable` restarts discovery (`restartNsd:166`) | none |
| Discovery | NSD snapshot; endpoint removed only on `onServiceLost` (`:112`); self-heal retry | `NetServiceBrowser` (`Discovery.swift:159–178`), `didNotSearch` log only |
| Endpoint | `resolvedHost` = first `hostAddresses` (`:283`); planner rotates adverts, not addresses (`DeviceCore.kt:666`) | hostname (`Discovery.swift:150`); `lastEndpoints` fallback (`Pairing.swift:2899`) |
| Who dials | lower id + presence (`connectTrustedPeersIfNeeded:1979`) | discovery: lower id; `scheduleReconnect` always |
| Connect | `connectWithTimeout` 5 s (`dial:460`) | `NWConnection`, 8 s incl. handshake (`scheduleConnectionTimeout:2932`) |
| Auth | handshake timeout 30 s, ECDH + SAS + signature, `completeIfConfirmed:2695` | same (`:2680`), 8 s |
| Liveness | 10 s read timeout, ping, dead at 30 s (90 s without support) (`handle:1749`) | ping 10 s (`scheduleHeartbeat:3198`), 30 s, never without support |
| Reconnect | `endSession:1857` → immediate / backoff; `scheduleReconnect:2974` 1→30 s; counter reset only on success | `endSession:1877` → `scheduleReconnect` 1→30 s |
| Session restore | `PeerLifecycle.sessionStarted`, `features.update` → `refreshNotificationTarget:1185`, `refreshMediaTarget:1207` | `PeerLifecycle`, state receive |
| Feature resync | notifications reconcile, media fresh state, telemetry resubscribe; `feature/resynced` = request sent, not confirmed | reacts to messages |

## 4. Problems and risks
1. **[R]** Android closes possibly working LAN sessions when the *default* network changes (e.g. to
   cellular): `onLost` of the default-network callback means "lost the status of being the default
   network. It might be disconnected" ([Android](https://developer.android.com/develop/connectivity/network-ops/reading-network-state)). **[H]** test.
2. **[K]** Stale / unsuitable endpoint (first address only; endpoint kept until `onServiceLost`; Mac stale hostname fallback).
3. **[K]** Slow detection (30–40 s; Mac never without heartbeat support).
4. **[K]** Backoff ignores network signals; Mac has no trigger.
5. **[K]** Authenticated session triggers resync, but completion is not verified; authenticated ≠ traffic **[N]** in practice.
6. **[R]** Same dial repeated when it cannot help (device-level EHOSTUNREACH); discovery restart only via `onAvailable`.
7. **[K]** Restart loses attempt counters, presence, open outages (only last summary persisted).
8. **[K]** No attribution of recovery (own dial vs inbound) and no record of the preceding action.
9. **[K]** Android/macOS asymmetries (heartbeat fallback, handshake timeout, who dials, network reaction).
10. **[K]** Dead listeners on both platforms (see 02).

## 5. Diagnostics V1 can / cannot
Can: detected outage start, reason, failed attempts and results, duration to authenticated session,
app restart during outage, listener down, default network lost (Android), notification/media resync
request (Android). Cannot: true silence start, discovered vs reachable, used address/kind, who
recovered, preceding action, resync completion, recurrence, any `net/*` / `feature/*` on macOS.

## 6. Metrics (no values — no real data)
| Metric | Definition | From V1? | Missing |
|---|---|---|---|
| Detection time | detection − last received | partly | store `lastReceivedAt` with outage |
| Recovery time | authenticated − detection | yes | — |
| Functional recovery | confirmed feature resync − detection | no | confirmed `feature/resynced` (both platforms) |
| Failed attempts | `attempts` | yes | — |
| Wasted attempts | attempts whose result could not change (same address, same error, no network) | no | address kind, network state per attempt |
| Premature closes | `network_lost` close followed by traffic within X s / on the old session | no | close reason + first traffic time |
| Ineffective repetition | ≥ N identical consecutive results | partly | attempt history |
| Success by situation | recovered share per reason | yes (per device) | history of N outages |
| Recurrence | new outage within T after recovery | no | history |
| Feature resync success | confirmed / requested | no | confirmation |
| Undetermined share | `unknown` + `coincidental` / all | partly | who recovered |

## 7. Minimal data model (extends V1)
`obs` (phase, `lastReceivedAgeMs`, network yes/no, presence + address count, address kind),
`decision` (action, reason token, rule), `result` (result, who recovered, `featureResynced` per
feature confirmed/timeout), `attributable` (own dial + verified + first traffic in window, else
coincidental/unknown), incident id linking them, ring history of last N (e.g. 20) incidents per peer.

## 8. Test plan
| Scenario | Expected | Verification |
|---|---|---|
| Wi-Fi off/on | Android `onLost` → close, reconnect after `onAvailable` | hardware |
| Default network → cellular, LAN fine | must **not** close the LAN session (today it does [R]) | hardware + integration |
| Mac IP change | presence update, dial new address | hardware (DHCP renew) |
| Discovered, TCP unreachable | refused / host unreachable, bounded attempts | loopback (POC-1) + hardware (guest network) |
| Open but dead socket | probe, close before 30 s | POC-1 logic + integration |
| App restart during outage | `app_restarted` / continued outage | unit (V1) + hardware |
| Mac sleep/wake | detection after wake, fast reconnect | hardware (`pmset sleepnow`) |
| Reconnect OK, media not restored | detect incomplete recovery | integration + hardware |
| Concurrent dials | one session, no false outage | unit/integration (`MultiDeviceCore`) |
| Long unavailable peer | sparse logging, no battery impact | simulation + hardware (Mac off 1 h) |

## 9. Next steps
1 HW test + commit V1 → 2 add `lastReceivedAt` with outage, who recovered, address kind/count,
discovered/reachable, confirmed resync, N-incident history → 3 shadow Health Engine → 4 fix confirmed
problems and measure before/after → 5 learning on real experiences.

## Answers
- **Can we measure current decision quality?** Partly: duration, reason, attempts yes; detection
  time, wasted attempts, premature closes, attribution and functional recovery no.
- **Biggest data gaps:** true silence start, who recovered, address used, resync completion, history.
- **Hardware to verify:** default network → cellular with working LAN; roam / IP change; Mac sleep;
  restart during outage; features not restored after reconnect; whether discovery restart helps on S23.
- **Smallest highest-value step:** after committing V1, add `lastReceivedAt` with the outage, who
  recovered (own dial vs inbound) and address kind/count.
