# BRIDGEY — MD-11: CONNECTIVITY RECOVERY POC LOG

Working log for Part 11 (MD-11): proofs of concept for connectivity diagnostics, self-healing and
adaptive recovery. Every POC gets an entry with its question, what was built, how it was tested,
the results, and what it does **not** prove. The decision on what to implement is made at the end
(see "Decision"), based on these entries.

Rules for this log:
- Separate **proven** (code, tests on real sockets, hardware) from **simulated** and **assumed**.
- POCs are isolated: nothing here is wired into the production Core unless an entry says so.
- Every entry lists its files, test counts and hardware status.

Branch: `feature/multi-device` (base `a568282`). Status of all work below: **uncommitted**.

---

## Index

| # | POC | Status | Wired into app? | Hardware |
|---|---|---|---|---|
| 0 | Connectivity Diagnostics V1 (prerequisite) | implemented, reviewed | yes (diagnostics only) | pending |
| 1 | Self-healing connection (decision logic) | POC done | no | not tested |
| 2 | Adaptive connectivity learning | POC done | no | not tested |

---

## 0 — Connectivity Diagnostics V1 (prerequisite, not a POC)

**Question:** can we reconstruct an outage (why, how long, how many attempts, auto-recovered or
app restarted) from an export?

**Built:** `diagnostics/{android,macos}/LinkDiagnostics.*` — shared reason vocabulary (13 reasons,
`unknown` when not provable), per-peer `LinkOutageTracker` (trusted peers only), persisted last
outage per peer (`app_restarted`, `restartedDuringOutage`), export schema 2 (`peers[]`, events
with `peer`/`durationMs`/`attempts`). Hooks in `PairingCoordinator.kt` / `Pairing.swift`; no
change to connection behaviour. Documented in `diagnostics/README.md`.

**Tests:** Android `LinkDiagnosticsTest` 16, macOS `LinkDiagnosticsTests` 17 (suites 484 / 482 at
the time; re-checked 2026-10-13: Android 515 incl. POCs and the routing fix, macOS 482, all passing). Code review: 3 significant findings fixed (untrusted ids, lost restart evidence, false
outage while connected).

**Hardware:** not yet — work Mac SSH timed out, S23 wireless debugging off. Planned: Wi-Fi off/on
on S23, kill Mac app, `pmset sleepnow`, kill phone app mid-outage; export from both sides.

---

## 1 — POC-1: Self-healing connection

**Question:** can Bridgey tell a working session from a stale one, pick the right action, recover,
and *verify* the recovery (not just reopen a socket)?

**Current behaviour (audit):** heartbeat 30 s (both), Android also closes on default-network
`onLost`; `endSession` → reconnect (Android via discovery + planner, Mac via `scheduleReconnect`,
backoff 1–30 s) → new handshake → `PeerLifecycle.sessionStarted` → feature resync.
Main gaps: no probe of a suspect session (waits the full 30 s), "recovered" = authenticated, not
"traffic flows", backoff ignores network signals, stale endpoints, Mac has no path/wake handling.

**Built:** `android/app/src/main/java/dev/bridgey/android/LinkRecoveryPoc.kt` (not called by
production code): pure `LinkRecoveryPolicy` (OBSERVE → CLASSIFY → DECIDE) with states HEALTHY /
SUSPECT / DEAD / RECOVERING / RECOVERED_VERIFIED / BLOCKED and actions PROBE / CLOSE_STALE_SESSION
/ DIAL / WAIT_* / GIVE_UP; `RecoveryGate` (single-flight per peer). New inputs that Bridgey does
not track today: probe-sent time, "traffic since connected".

**Tests:** `LinkRecoveryPocTest` 9 (decision logic), `LinkRecoveryTransportPocTest` 4 (real loopback
sockets, test-only line protocol, not the Bridgey wire protocol):
- stale socket → PROBE → CLOSE → DIAL to the new endpoint → RECOVERED_VERIFIED (one dial);
- authenticated but silent new session is never counted as recovered;
- peer listed by discovery but refusing TCP → bounded attempts → GIVE_UP, stable;
- healthy session is probed when quiet, never restarted.

**Proven:** decision rules; isolation; behaviour on real sockets. **Simulated:** the network change
(peer goes silent + new port). **Not proven:** any of it on S23/Macs; macOS side.

---

## 2 — POC-2: Adaptive connectivity learning

**Question:** can past outcomes safely and measurably improve the choice among existing recovery
actions?

**Audit:** Diagnostics V1 records outages, not per-action outcomes — no real training data exists
yet. Real actions today: dial on backoff (default), dial now, discovery restart (Android
`restartNsd`, currently only triggered by network callbacks), close session.

**Built:** `android/app/src/main/java/dev/bridgey/android/LinkRecoveryLearningPoc.kt` (not called by
production code):
- experience = outage kind (from V1 reasons) + strategy + outcome (SUCCEEDED / FAILED incl. "too
  slow" > 30 s / UNKNOWN / COINCIDENTAL) + time to verified; no ids, IPs, BSSIDs, content; ≤ 200;
- attribution: success only for the strategy's own dial producing a verified session; peer dialling
  in = COINCIDENTAL (counts neither way);
- `AdaptiveRecoveryPolicy`: Beta-Bernoulli per (context, strategy), 14-day half-life, lower
  confidence bound; replaces the default only with enough evidence and a clearly better pessimistic
  estimate; fixed allowed set; AUTH/PROTOCOL failures and "no network" never adapted; exploration
  only in explicit learning mode.

**Tests:** `LinkRecoveryLearningPocTest` 16 (all 12 required properties + simulation).

**Simulation (deterministic, 300 outages, paired — every strategy on the same situation):**

| Environment | Strategy | Success ≤ 30 s | Mean recovery | Wasted attempts |
|---|---|---|---|---|
| Roaming (endpoint often stale) | fixed | 38 % | 38.6 s | 975 |
| | adaptive | **95 %** | **7.8 s** | **96** |
| Mac restarts (endpoint valid) | fixed | 70 % | 16.9 s | 815 |
| | adaptive | 70 % | 18.2 s | 830 |

- Roaming: learned "restart discovery first"; cost ≈ +3 s in the 97/300 outages where the endpoint
  was not stale.
- Mac restarts: correctly no adaptation; small cost only from initial exploration.
- The simulation found a real design bug (exploration stopped just below the evidence threshold
  because of ageing) — fixed.

**Proven:** decision properties, safety limits, determinism, persistence. **Simulated:** discovery
times (3 s after restart / 45 s on its own), stale-endpoint probability, inbound recoveries.
**Not proven:** that a discovery restart actually speeds up recovery on the S23; real timings.

---

## Related research
All MD-11 documents live in this folder (`docs/md11/`, see `README.md`):
- `01-connectivity-recovery-audit.md` — connectivity & recovery audit + competitive benchmark
- `02-listener-and-macos-lifecycle-verification.md` — verification of listener / macOS lifecycle paths
- `03-connectivity-diagnostics-audit.md` — diagnostics audit (basis for entry 0)
- `04-google-identity-research.md` — Google identity & native cross-device capabilities
  (2026-10-13): recommends local hardening first (Secure Enclave / StrongBox, attestation); Google
  sign-in only as an optional pairing signal after experiment E1.
- `05-spotify-connect-research.md` — Spotify Connect discovery / identity / connectivity lessons
- `06-cloud-fallback-research.md` — optional cloud fallback (FCM / APNs / relay), POCs C1–C4
- `07-health-engine-vision.md` — Health / Selfcare Engine product vision + minimal cloud
- `08-phase0-decision-quality-audit.md` — Health Engine Phase 0: current decision quality
- `09-identity-trust-policy.md` — identity & trust audit and policy (F1–F9)
- `10-context-incident-timeline.md` — incident timeline on top of Diagnostics V1
- `11-architecture-decisions-roadmap.md` — decisions (made / open) and roadmap

## Open questions (to answer with further POCs / hardware)
- Does `restartNsd` on the S23 shorten recovery after a roam? (measure before trusting POC-2)
- How long does Android NSD take to report a moved Mac without a restart?
- Was the 2026-10-11 outage device-level or process-level? (Diagnostics V1 export on next outage)
- macOS: does NWPathMonitor / didWake give usable triggers?

## Planned POCs
_(add here)_

## Decision
Recommendation (not yet approved): see `FINAL_REPORT.md` §6; decisions and roadmap in
`11-architecture-decisions-roadmap.md`.
