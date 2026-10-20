# MD-11 / 11 — Architecture Decisions & Roadmap

2026-10-13 · branch `feature/multi-device` · base `a568282` · everything below the base is
**uncommitted**. Inputs: documents 01–10, `FINAL_REPORT.md`, `POC_LOG.md`, and the code and tests as
re-checked today:
- macOS: `swift test` **482 / 482** passed (run today, in a copy without `my-doc/`).
- Android: `testDebugUnitTest` **515 / 515** passed today, after the routing fix below.
- Android `lintDebug` locally reports 18 errors, all in files MD-11 does not touch
  (`BridgeyNotificationListenerService.kt` NewApi, `strings.xml` MissingTranslation,
  `BridgeyInputMethodService.kt`, `WebHandoffPocService.kt`).
  **[N]** Why this differs from the CI run on `a568282` has not been checked.

Product principles kept as constraints:
- local-first;
- no mandatory cloud;
- stable device identity independent of IP and hostname;
- explicit trust, separate authorization;
- local Health Engine;
- cloud only for minimal telemetry and notifications;
- no content or files through the cloud.

---

## A. Works and verified (code + tests + real devices)

| Item | Evidence |
|---|---|
| Peer-centric multi-device Core (MD-1…MD-10): sessions per device id, reconnect planner, heartbeat 10 / 30 s, backoff 1–30 s, NSD self-heal | on `main` `a568282`, CI, hardware use since MD-1 |
| Pairing: ECDH + 6-digit SAS + identity-key signature; pinned key per device id, never rebound | code (09 §2), unit tests, used daily |
| All payloads AES-GCM with a per-session key | code (09 §2) |
| Notifications / media to one target Mac (MD-9 / MD-10) | hardware-validated by the user (M4 + work Mac + S23) |
| Local-only operation, no account | by construction |

## B. Implemented, not verified on real devices

| Item | State |
|---|---|
| Connectivity Diagnostics V1 (POC_LOG 0) | reviewed; Android 16 + macOS 17 unit tests; **hardware test pending**; uncommitted |
| Routing switch fix (2026-10-13, outside MD-11) | `DeviceList.kt` `selectedStandsInForPreferred`, `MainActivity.kt` `PreferredDeviceOfflineRow`, +2 tests in `DeviceListTest`. Bug: when the preferred Mac was offline and the only connected Mac was its stand-in, there was no way to switch, and notifications went nowhere. The MD-9 / MD-10 "no fallback" rule is unchanged. Uncommitted, not yet on the S23 |

## C. POC only (isolated, not wired)

| Item | Proven | Not proven |
|---|---|---|
| POC-1 self-healing decision logic | decision rules (9 tests), real loopback sockets (4 tests) | anything on S23 / Macs; macOS side; two missing production signals |
| POC-2 adaptive learning | safety properties, determinism (16 tests); benefit **inside a simulation with assumed parameters** | that a discovery restart helps on the S23; real timings |

## D. Research proposals only

- Identity & trust policy items F1–F9 (09).
- Incident timeline extensions (10).
- Try-all-addresses and discovered-vs-reachable (05, 08).
- Shadow Health Engine (07 §8).
- Hardware-backed keys and attestation (04 E2 / E3).
- Google identity as an optional signal (04).
- Cloud fallback relay and C1–C4 (06).
- Minimal opt-in telemetry (07 §4).

## E. Decisions already supported by evidence

| # | Decision | Basis |
|---|---|---|
| E1 | Device identity = device id + pinned P-256 key; IP / hostname / mDNS / account are hints only | code (09 §1, F4) |
| E2 | Diagnostics first, automatic recovery only from measured findings | user direction; 08 (decision outcomes are not measurable today) |
| E3 | The Health Engine is local and deterministic; learning may only **order** allowed safe actions; AI is not in the decision loop | 07 §3; POC-1 / POC-2 design |
| E4 | No adaptive behaviour in production before real, attributed experiences exist | POC-2 limits (C) |
| E5 | Extend `BridgeyDiagnostics` / `LinkOutageTracker`; no parallel logging framework | 10 §3 |
| E6 | Any cloud is optional and needs our own relay (no FCM on macOS) and a new per-pair key → protocol change | 06 §1 |
| E7 | Never fail over to the cloud on SUSPECT; return only after RECOVERED_VERIFIED | 06 §4, POC-1 states |
| E8 | Google identity never replaces or bypasses the pinned key | 04 §C–E |
| E9 | Notifications / media keep "one target, no automatic fallback"; switching stays explicit | MD-9 / MD-10 decision, reconfirmed by the user 2026-10-13 |

## F. Decisions still needed (owner: user)

| # | Question | Needed before |
|---|---|---|
| F1 | Unsolicited pairing offer: notification instead of a code prompt, and codes shown on **both** sides? (09 F1) | identity step I-3 |
| F2 | Authorization defaults for a newly paired device (all features vs safe baseline + grants) (09 F8) | any pairing UX work |
| F3 | Protocol v2 (authenticated envelope, separate derived keys) — when, and bundled with what? (09 F5 / F6) | any wire change |
| F4 | Which recovery actions may ever run automatically (probe, close stale, discovery restart)? | Health step H-3 |
| F5 | Is a cloud relay wanted at all, and who would run it? | any cloud step |
| F6 | Export privacy wording: are 8-character id prefixes acceptable in exports? (10 §2) | V1 commit |

---

## G. Roadmap

Rule: one lane moves at a time unless a step is tiny. Each step has a check that can fail.

### Dependencies
```
V1 hardware test + commit ──► Diagnostics D-2..D-4 ──► Health H-1 (shadow) ──► H-2/H-3
        │                                │
        ├──► Core C-1..C-3 (fixes driven by exports)
        └──► Identity I-1, I-2 (independent, small)
Cloud: only after H-3 and decision F5
```

### Diagnostics & Incident Timeline
| Step | Content | Check |
|---|---|---|
| **D-1** | V1 hardware test (Wi-Fi off/on, kill Mac app, `pmset sleepnow`, kill phone app mid-outage) → fix the export text → commit | exports from S23, M4 and the work Mac rebuild each scenario |
| D-2 | `lastReceivedAt`, `by`, `firstTrafficAt` in `OutageSummary` (10 §7.2) | detection time and attribution visible in an export |
| D-3 | Incident id, 20-incident history, 30-day cap | timeline survives a restart |
| D-4 | Discovery fields, `trust/identity_mismatch`, confirmed resync | "discovered but unreachable" and "feature stuck" visible |

### Core / Connectivity (only fixes the exports or code confirm)
| Step | Content | Check |
|---|---|---|
| C-1 | Listener supervisors on both platforms (02, confirmed restart-requiring path) | killed listener comes back without an app restart |
| C-2 | Android: try all advertised addresses (05, 08 F2) | dial succeeds when the first address is stale |
| C-3 | Mac: `NWPathMonitor` + wake trigger (02) | reconnect after `pmset sleepnow` without waiting for backoff |
| C-4 | Android: decide default-network `onLost` handling **after** the hardware test of 08 risk 1 | working LAN session survives a switch to cellular |

### Identity & Trust
| Step | Content | Check |
|---|---|---|
| I-1 | BLOCKED on identity mismatch: stop dialing, one event, user text (09 F3) | no reconnect loop after a Mac key reset |
| I-2 | Forgotten-device deny-list (09 F2) | a forgotten peer causes no prompt |
| I-3 | Unsolicited-offer handling + codes on both sides (09 F1, needs decision F1 and ux-designer) | the user always compares two codes |
| I-4 | Secure Enclave / StrongBox spike (04 E2) | key created, signs, survives restart |
| I-5 | Protocol v2 (09 F5 / F6), only together with another planned wire change (F3) | — |

### Health / Selfcare Engine
| Step | Content | Check |
|---|---|---|
| H-1 | Shadow engine (Android, dev flag): POC-1 decisions on real state, logged, **nothing executed** (07 §8) | 0 "close" recommendations for healthy sessions over 1 h of normal use |
| H-2 | User-facing explanation of the current state from reason tokens (templates, no AI) | — |
| H-3 | First automatic action (probe) behind a flag, after decision F4; measure before / after | detection < 30 s without false closes |
| H-4 | Adaptive ordering (POC-2) only on real attributed experiences | beats the default on real data, not in simulation |

### Optional cloud (minimal telemetry + push only)
| Step | Content | Gate |
|---|---|---|
| X-1 | C3 / C4 offline (signed envelope + dedupe, failover decision in simulation) | after H-3, decision F5 |
| X-2 | Opt-in aggregated telemetry (counts and histograms only) | separate privacy review |
| X-3 | Push via relay (C1 FCM on S23, C2 APNs on M4) | relay owner decided |

## H. Priorities and next step

1. **D-1** (V1 hardware test → commit). Everything else depends on real exports. The routing fix (B)
   can be deployed in the same S23 session.
2. **I-1** and **C-1**: small, local, already confirmed by code; they remove restart-requiring and
   looping states.
3. **D-2**, then **H-1**.

Out of scope until the gates above are met: production learning, cloud, Google sign-in, protocol v2,
authorization-default changes.

**Concrete next step:** enable wireless debugging on the S23 and SSH on the work Mac. Then deploy V1
plus the routing fix, run the four D-1 scenarios and collect the three exports.

## I. Main risks

- Building H-* before D-* is done: decisions without measurement (08).
- Over-reading the POC-2 simulation numbers (C).
- Scope creep into cloud or identity redesign. 09 deliberately proposes only small local fixes.
- Wire-protocol changes slipping in through I-3, D-4 or X-*. Each needs explicit approval.
