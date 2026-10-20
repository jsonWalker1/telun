# MD-11 — Final Report: Connectivity, Recovery & Health Engine

Date 2026-10-13 · branch `feature/multi-device` · base `a568282` · **all MD-11 work uncommitted**.

## 1. Why MD-11
On 2026-10-11 the S23 lost its connection to the Macs and recovered only after the app was
restarted. The user called this unacceptable and asked to find out why and fix it, **diagnostics
first, automatic recovery only on the basis of the findings**. MD-11 is that work.

## 2. Status
| Item | Kind | State | Proven by | Hardware |
|---|---|---|---|---|
| Diagnostics V1 | production code (diagnostics only) | implemented, reviewed, review issues fixed | 16 Android + 17 macOS unit tests | **pending** |
| POC-1 self-healing decision logic | isolated POC | done | 9 decision tests + 4 loopback socket tests | not tested |
| POC-2 adaptive learning | isolated POC | done | 16 tests incl. simulation | not tested |
| Audits 01–03, 08 | read-only | done | code reading (line refs) | — |
| Research 04–07 | read-only | done | public docs (linked) | — |
| Identity & trust (09), incident timeline (10), decisions & roadmap (11) | read-only | done | code reading, tests re-run 2026-10-13 | — |

No POC code is referenced by production code (checked with `git grep`). Nothing changes the wire protocol.

## 3. What we know about the outage (from code, not yet from a measured export)
Paths that can leave a peer disconnected until the app restarts, or make recovery slow:
1. **Dead listeners** (Android accept loop, Mac `NWListener`) are not restarted → inbound dials
   fail until restart (02). Diagnostics V1 now logs `link/listener_down`.
2. **macOS has no network or wake trigger**: no `NWPathMonitor`, no wake handling; it relies only
   on backoff (02).
3. **Android uses only the first mDNS address** and keeps the endpoint until `onServiceLost`, so it
   can keep dialing a stale endpoint (01, 05, 08).
4. **The default-network `onLost` closes all sessions**, including LAN sessions that may still work
   (risk, needs a hardware test) (08).
5. **Detection takes 30–40 s**; the Mac never declares a peer dead without heartbeat support (08).

Which of these caused the 2026-10-11 outage is **unknown**. Diagnostics V1 exists to answer that on the next outage.

## 4. POC results, honestly
- **POC-1**: a deterministic per-peer state machine (HEALTHY → SUSPECT → DEAD → RECOVERING →
  RECOVERED_VERIFIED / BLOCKED) with single-flight. The decisions are correct in tests and the
  socket error classes are real (loopback). Production lacks two inputs it needs: the time the last
  probe was sent, and traffic since connect.
- **POC-2**: Beta-Bernoulli learning per context and strategy, conservative (lower confidence
  bound, minimum evidence, decay, security never adapted). In a **simulated** roaming scenario,
  recovery went from 38 % to 95 % within 30 s (38.6 s → 7.8 s on average), but 97 cases got worse.
  The simulation of peer restarts showed no benefit and no adaptation.
  - **These numbers come from model parameters we assumed, not from measurements.** They do not
    show that a discovery restart helps on the S23.

## 5. Research conclusions
- **Spotify Connect (05):** "discovered" ≠ "reachable"; try every advertised address; record
  where an error came from; keep a temporary error separate from a disconnect.
- **Cloud fallback (06):** possible only with our own relay (FCM does not exist on macOS; APNs
  needs a server). E2E would need a new per-pair key, which is a protocol change. Use it only after
  DEAD has been verified, never on SUSPECT. This is a later phase.
- **Google identity (04):** harden locally first (Secure Enclave / StrongBox, attestation). Google
  sign-in could later be an optional pairing signal; it is not a basis for trust.
- **Health Engine vision (07):** the differentiator is "local, no account, explained and verified
  recovery". AI does not belong in the decision loop. The honest claim today is "Local by design."
- **Decision quality (08):** we can measure recovery duration, reason and attempt count. We cannot
  yet measure detection time, wasted attempts, premature closes, who recovered, or whether features
  came back.

## 6. Recommended decision and order (needs approval)
The detailed roadmap per area (diagnostics, core, identity, Health Engine, cloud) with checks and
open decisions is in `11-architecture-decisions-roadmap.md`; this is the short version.

1. **Diagnostics V1: hardware test, then commit.**
   - Scenarios: Wi-Fi off/on; kill the Mac app; `pmset sleepnow`; kill the phone app during an outage.
   - Compare the exports from the S23, the M4 and the work Mac.
2. **Small diagnostics additions** (still diagnostics only):
   - store `lastReceivedAt` with the outage;
   - who recovered (own dial or inbound);
   - address kind and count;
   - discovered vs reachable;
   - confirmed feature resync;
   - history of the last N incidents.
3. **Fix the paths that require a restart**, only those the code already confirms:
   - listener supervisors on both platforms;
   - try all addresses on Android;
   - `NWPathMonitor` and wake trigger on the Mac;
   - default-network `onLost` handling, after the hardware test confirms the risk.
4. **Shadow Health Engine** (Android, dev flag):
   - It computes POC-1 decisions on real state and only logs them.
   - Success criterion: it never recommends closing a healthy session.
5. **First low-risk action** (probe) behind a flag; measure before and after.
6. **Adaptive layer (POC-2)** only once there are real attributed experiences.
7. **Cloud** (C3/C4 offline first, then C1/C2), only if the local layer is not enough.

Not recommended now: wiring POC-2 into production, any cloud work, Google sign-in.

## 7. Open questions
- What caused the 2026-10-11 outage: the device, the process, or a listener? We need an export from the next outage.
- Does `restartNsd` on the S23 shorten recovery after a roam?
- Does Android NSD report several addresses for the Macs (IPv4/IPv6/link-local)?
- Does a default-network change to cellular close a working LAN session?
- Do `NWPathMonitor` and wake on the Mac give usable triggers?

## 8. Out of scope / unchanged
- KVM is frozen.
- WhatsApp call notification fix: not started.
- No wire-protocol change.
- No new event bus or framework.
- `my-doc/` untouched.
- `/Applications/Bridgey.app` untouched.
