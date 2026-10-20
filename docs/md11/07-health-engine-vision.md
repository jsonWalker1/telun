# MD-11 / 07 — Research: Bridgey Health / Selfcare Engine + Minimal Cloud (product vision)

Research only, 2026-10-13. **[F]** fact, **[K]** code state, **[D]** recommendation, **[H]** hypothesis.

## 1. Vision
A connection that (1) notices when something is wrong, (2) explains why in plain language
("the router blocks devices from talking", "the phone is saving battery", "the Mac is asleep"),
(3) takes only safe steps, (4) verifies that features work again (not just a socket), (5) learns
what helps in the user's environment — locally, without an account. Diagnostics, automatic
recovery and adaptive learning are **three capabilities at different maturity**; only the first
exists (uncommitted).

## 2. Have vs missing
| Area | State |
|---|---|
| Heartbeat, reconnect backoff, NSD self-heal, Android `onLost` | [K] production |
| Feature resync after reconnect, `PeerLifecycle` | [K] production (MD-9/10) |
| Diagnostics V1 | [K] implemented, reviewed, uncommitted, no hardware test |
| POC-1 decision logic | [K] POC, 13 tests; needs two signals production lacks |
| POC-2 adaptive learning | [K] POC, 16 tests; benefit only in simulation with assumed parameters |
| Incident timeline / history | missing (last outage only) |
| Discovered vs reachable, address info, error origin | missing |
| Listener self-restart, Mac network/wake | missing (confirmed restart-requiring paths) |
| Hardware-backed identity (Secure Enclave / StrongBox) | missing |
| Cloud | none |

## 3. Architecture [D]
- **Core / Connectivity** executes: dial (all addresses), probe, close, discovery restart, listener restart.
- **Diagnostics** records: per-peer incident timeline (discovered / reachable / verified / feature restored), reasons, origin, actions, outcomes.
- **Health Engine** decides: deterministic per-peer state machine (POC-1), allowed actions only, attempt limits, single-flight, success = traffic after connect + feature resync.
- **Adaptive layer** only orders allowed actions by verified outcomes (POC-2), with confidence; default without data; never touches permissions/trust.
- **Features** report "resync done" and own their state.
- Deterministic: security, limits/backoff, success definition, allowed set. Learnable: order/timing of safe actions. AI: at most plain-language explanation (templates suffice); **not in the decision loop**.
- Identity: history keyed by `deviceId` + pinned key; reinstall = new device and new history.

## 4. Minimal cloud
- **[F]** Push needs a relay (FCM not on macOS; APNs for Mac; server credentials).
- Telemetry [D]: opt-in, aggregated counts (outages by reason class, recovery-time histograms, app/OS version), daily batch, no ids/IP/BSSID/content/exports, retention ~90 days; never drives decisions.
- Push [D]: minimal, E2E encrypted with the pair key, signed by Bridgey identity; relay sees routing + size only.
- Cloud outage = no local impact. Cloud delivery is a separate event and **never closes a local outage**.

## 5. Competitive opportunity
- **[F]** Microsoft asks users to fix battery optimisation and AP isolation manually ([Phone Link](https://support.microsoft.com/en-us/windows/apps/phonelink/troubleshooting-the-phone-link)); Apple lists requirements, no self-diagnosis ([Handoff](https://support.apple.com/en-us/102426)).
- **[F]** Intel Unison shut down on 2025-06-30 ([Android Central](https://www.androidcentral.com/apps-software/intel-unison-a-powerful-and-free-app-bridging-android-phones-and-pcs-is-shutting-down), [XDA](https://www.xda-developers.com/intels-discontinue-unison-app-in-june/)).
- **[D]** Differentiate by local + no account + explained and verified recovery — not remote control or sync. **[H]** competitors do not do automatic diagnosis (internals not public).

## 6. Risks & over-expectations
"Learning" without data; problems the app cannot fix (device-level network, AP isolation, battery
saving) — detect and explain only; false success; unnecessary interventions; cloud operations;
AI adds nothing to the decision loop.

## 7. Order
1 HW test + commit Diagnostics V1 → 2 diagnostics additions (discovered/reachable, address kind,
origin, history) → 3 fix restart-requiring paths (listeners, all addresses) → 4 shadow Health Engine
→ 5 first low-risk action (probe) behind a flag, measure → 6 adaptive layer on real data →
7 cloud: C3/C4, opt-in telemetry, push (C1/C2).

## 8. First realistic POC — shadow Health Engine
Android only, dev flag (default off); at each heartbeat tick build `LinkObservation` from real state
and log the decision, **perform nothing**; add the two missing signals (last ping sent, traffic since
connect). Success: 0 "close" recommendations for healthy sessions; DEAD recognised earlier than 30 s
where the peer really vanished; export reconstructs the sequence. Scenarios: Wi-Fi off/on, roam,
kill Mac app, `pmset sleepnow`, 1 h normal use.

## 9. Positioning
| Claim | Status |
|---|---|
| "Works locally, no account, no cloud" | verifiable today |
| "Pairing protected by on-device cryptography, confirmed by a code on both sides" | verifiable today |
| "Reconnects automatically after network loss" | partly — exists, timings unmeasured |
| "Tells you why the connection fails" | hypothetical (reasons collected, no user explanation) |
| "Self-healing continuity" | hypothetical until steps 4–5 + measurements |
| "Learns what works in your network" | vision (simulation only) |
| "Your devices. In sync. On their own." | vague, promises autonomy we lack — not recommended |
| "Local by design. Cloud when useful." | strong principle; today honestly only "Local by design." |
