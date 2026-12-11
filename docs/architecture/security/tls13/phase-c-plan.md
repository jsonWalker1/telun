# Phase C plan: TLS 1.3 for the control connection (revision 3, 2026-12-11, PLAN ONLY, nothing implemented)

Baseline: Phase A `d606333` / `a72b027` / `e8e0ea7`, Phase B `e1cf4fc` (committed separately). Phase C changes the **control connection only**. Video, KVM input, their TCP transports and `channelToken` are out of scope and untouched, and they are **not a release blocker of Phase C**. The wire format of `tls.auth` is `wire.md` plus `vectors/`; **no field is added (no "purpose")**. QR pairing, identity key formats, the Trust Registry and cryptographic primitives are not changed. Removing v1 is **not part of Phase C**.

Revision 1 (2026-12-11) was a first draft, revision 2 folded in the owner's first answers, revision 3 folds in rules R1-R4 and replaces the state machine of section 4 (the conflicts OQ-R1 and OQ-R2 of revision 2 are resolved). `decisions.md` keeps the earlier statements. History of decisions stays in `decisions.md`.

## 0. Status labels

| Label | Meaning |
|---|---|
| **APPROVED** | owner decided (source and date given) |
| **PROVISIONAL** | owner approved as a working value, not yet a verified fact |
| **OPEN** | not decided; no value is invented here |
| **UNVERIFIED** | a claim that needs evidence not yet produced |
| **BLOCKING** | an OPEN or UNVERIFIED item that stops a named milestone |

`decisions.md` uses APPROVED / PROPOSED / OPEN / BLOCKED; PROVISIONAL here is an APPROVED value that stays confirmable, BLOCKING is BLOCKED for a milestone.

## 1. Decisions

| # | Decision | Status |
|---|---|---|
| D22 | separate TLS port; v1 stays on **42458**; TLS endpoint **42459** | **PROVISIONAL** (owner, 2026-12-11) |
| D-C4 | discovery: additive TXT key `tls=<port>` on the existing service `_bridgey._tcp.`; **no second service type** | **APPROVED** (owner, 2026-12-11) |
| D21 | state model `V1_ONLY → TLS_ANNOUNCED → TLS_REQUIRED` is in Phase C, with R1-R4 (§4.1): `TLS_ANNOUNCED` informational, `TLS_REQUIRED` only after a successful `tls.auth`, no time-based transition | **APPROVED** (owner, 2026-12-11, rules R1-R4) |
| D-C5 | new pairs start in `V1_ONLY` (born-TLS needs QR changes, D24/D24a, not opened) | **APPROVED** |
| D-C6 | TLS availability is **declared** by an additive field in the encrypted v1 `features.update`; the declaration may set only the informational `TLS_ANNOUNCED` and **never** leads to `TLS_REQUIRED` | **APPROVED as direction**; field structure **PROVISIONAL** (§5); compatibility with builds older than 2026-08-15 **UNVERIFIED** |
| D-C7 | leaf rotation: new leaf at listener start, then every 24 h; existing connections are not interrupted | **APPROVED** |
| D-B1 | TLS transport needs macOS 15+; app target stays macOS 13 | **APPROVED** |
| D-C1 | Android variant A: app `minSdk` 26, TLS API 31+; if safety cannot be shown, stop and present variant B | **APPROVED, then SUPERSEDED the same day by D-P1** (below); kept as history |
| D-P1 | **Platform floor:** the official release supports Android 12+ (API 31+) only; Android 8-11 (API 26-30) are not supported, no fallback, no compatibility mode, no alternative transport. macOS: app target stays 13, TLS transport needs 15+ (D-B1) | **APPROVED** (owner, 2026-12-11) |
| D-C2 | control connection only | **APPROVED** |
| D-C3 | no wire change without a separate decision and new vectors | **APPROVED** |
| D35 | end of v1 and the override expiry (the former `TLS_ANNOUNCED` deadline no longer exists, R2) | **OPEN** (no value, no date, **no time-based transition into `TLS_REQUIRED`**) |
| P9 | measured values of the admission design | **PROVISIONAL design inputs** until checked against the real scheduler and connection lifecycle (§7) |

## 2. Port 42459 (D22, PROVISIONAL)

Collision check performed in this repository (2026-12-11):

| Finding | Evidence |
|---|---|
| Production listeners: Mac `NWListener` on 42458 (`Pairing.swift:3666`), Android `ServerSocket(42458)` (`PairingCoordinator.kt:133`, `:1103`); discovery default port 42458 (`Discovery.swift:70`, `NsdDiscoveryService.kt:377`) | source |
| Video/input channels use ephemeral ports (`NWListener(.any)`, `ServerSocket(0)`) | source |
| `42_459` also appears as an Android **notification id** (`BridgeyConnectionService.kt:509`): a different namespace, no conflict | source |
| `experiments/ble-transport-poc` (manual POC, "never the production") listens on 42459 | source |
| `SmbPocServer.kt` uses 44137/44138/44445 | source |
| **Ephemeral range:** this Mac 49152-65535 (`sysctl`), so no overlap. Android/Linux default 32768-60999 includes 42459, as it includes 42458: a random outgoing or auxiliary socket could occupy the port; the listener bind then fails and must be reported as a typed error and retried like the existing listener (same exposure as 42458) | sysctl on this Mac; the Android range is the Linux default, **not read from a device** (UNVERIFIED) |

Not checked: other software on user machines or networks. The decision stays a **documented working value, not a verified production fact**; changing it is one constant per platform. Before C3 starts, repeat the repository check and read the Android range from the Samsung (`cat /proc/sys/net/ipv4/ip_local_port_range`).

## 3. Discovery (D-C4, APPROVED)

Today one Bonjour/NSD service `_bridgey._tcp.` advertises port 42458 with TXT `id,name,version,platform,type` (`NsdDiscoveryService.kt:228-234`, `Discovery.swift`), and `PeerEndpoint` carries host and port (`DeviceCore.swift:53`, `DeviceCore.kt:49`).

- New additive TXT key `tls=<decimal port>`. Proposed validation: a decimal integer 1024-65535; anything else (missing, empty, non-numeric, out of range, duplicated) means "no TLS endpoint advertised", never an error that changes state.
- **TXT is an unsigned availability hint.** It is not evidence of identity, authentication or trust. It only says where to try a TLS dial. Trust is decided by `tls.auth` against the pinned identity key.
- **Missing or wrong TXT never downgrades.** For a pair in `TLS_REQUIRED` a missing/forged `tls` means "no TLS route now": the pair waits and reports why; it does not try v1 (migration.md rows 6, 7). It is **not** the persistent declaration (`TLS_ANNOUNCED`) and not a verification; for a pair below `TLS_REQUIRED` it can at most suggest where to try TLS (the dial policy is OQ-R7).
- Older peers ignore unknown TXT keys. **Evidence status:** the keys are read by name in both discovery parsers (source reading, `Discovery.swift:34`, `NsdDiscoveryService.kt`); an executed test with an old-format advertisement is **UNVERIFIED** and is required in C8.
- `PeerEndpoint` gains a `transport` kind (`v1`/`tls`) in C8; presence merges both endpoints per device. A forged advertisement can at most cost a failed dial.
- No second service type is added.

## 4. Per-device migration state machine (revision 3, 2026-12-11; owner rules R1-R4)

Three facts must never be confused (R3), and each lives in its own place:

| # | Fact | Where it lives | What it proves |
|---|---|---|---|
| 1 | **declared**: the peer said it supports TLS | persisted informational state `TLS_ANNOUNCED` (set from the encrypted v1 `features.update`) | only that the peer declared it; **not** that TLS works, **not** the peer's identity |
| 2 | **verified**: a TLS connection passed `tls.auth` | the event "`tls.auth` succeeded" (pinned identity verified over this connection's exporter) | that this pair authenticated over TLS once |
| 3 | **required**: TLS is mandatory for this pair | persisted state `TLS_REQUIRED` | policy: v1 is refused for this pair |

The unsigned discovery TXT `tls=<port>` is **none of the three**: it is neither a substitute for the persisted state nor for authentication; it only suggests where to dial.

### 4.1 Rules

- **R1.** `V1_ONLY → TLS_ANNOUNCED` may happen when the peer's TLS announcement is received (§5). `TLS_ANNOUNCED` is a **non-restrictive persistent record of the peer's declared capability**. It must not change the security requirements of any connection, must not forbid v1, proves neither that TLS works nor the peer's identity, and cannot by itself cause `TLS_REQUIRED`.
- **R2.** `TLS_ANNOUNCED → TLS_REQUIRED` is allowed **only after a successful `tls.auth`**. There is **no transition by deadline, pair age or D35**, and no time value can change a state to `TLS_REQUIRED` without a successful `tls.auth`. D35 stays OPEN; no date is invented.
- **R3.** Declared, verified and required stay distinct (table above), also after a restart.
- **R4.** Fail-closed: once `TLS_REQUIRED`, there is no automatic return to v1; a missing or forged TXT never causes a downgrade; a TLS failure is not a reason to use v1; the explicit override (§9) is a separate, bounded, auditable mechanism. An ambiguous persistence result or an interrupted process never selects a weaker state automatically.

New pairs start in `V1_ONLY` (D-C5). Born-TLS (migration.md row 4) needs D24/D24a and is not in Phase C.

### 4.2 Transition table (normative for Phase C; supersedes migration.md rows 1-3 where they differ)

| Current state | Event | New state | Security consequence |
|---|---|---|---|
| `NONE` | pairing completes (QR v1, unchanged) | `V1_ONLY` | no TLS requirement; the state record is created |
| `V1_ONLY` | the peer's TLS announcement arrives inside an authenticated, encrypted v1 session | `TLS_ANNOUNCED` | **none**: informational record only; allowed transports unchanged; nothing proven. If the write fails the state stays `V1_ONLY` (no security effect) |
| `V1_ONLY` | announcement absent, malformed, repeated, or any unauthenticated claim (TXT, TLS alert, v1 field outside the session) | `V1_ONLY` | ignored; no state change |
| `TLS_ANNOUNCED` | the peer announces again, or stops announcing | `TLS_ANNOUNCED` | none; a withdrawn declaration does not lower or raise anything (whether it should be recorded is OPEN, OQ-R3) |
| `TLS_ANNOUNCED` | `tls.auth` succeeds (dialer: `ok` received in "auth_dialer sent"; acceptor: `auth_dialer` verified and pin and revocation re-read) | `TLS_REQUIRED` | **the only way into `TLS_REQUIRED` from `TLS_ANNOUNCED`**; v1 is refused for this pair from now on. State is written **before** the connection is declared connected (dialer) or `ok` is sent (acceptor); a failed or ambiguous write means the connection is **not established** and no `TLS_REQUIRED` is claimed (§4.4) |
| `TLS_ANNOUNCED` | time passes, a deadline, the age of the pair, D35 | `TLS_ANNOUNCED` | **no time-based transition exists** |
| `TLS_ANNOUNCED` | a TLS attempt fails for any reason | `TLS_ANNOUNCED` | no state change; v1 is not forbidden in this state, so there is no downgrade to defend; the failure is logged locally |
| `V1_ONLY` | `tls.auth` succeeds (no announcement was recorded) | **not defined** | **OPEN (OQ-R7)**: the rules define only `TLS_ANNOUNCED → TLS_REQUIRED`. Until decided the state is unchanged (no strengthening claimed); the connection itself is authenticated by `tls.auth` |
| `TLS_REQUIRED` | a v1 handshake from this deviceId | `TLS_REQUIRED` | closed before any key work; counted locally; never accepted as v1 (migration.md row 6) |
| `TLS_REQUIRED` | TLS failure of any kind, TXT missing or forged, TLS port blocked, timeout | `TLS_REQUIRED` | no connection, visible reason, normal backoff; **no v1** |
| `TLS_REQUIRED` | the peer stops announcing or the TXT disappears | `TLS_REQUIRED` | none; no downgrade |
| `TLS_REQUIRED` | explicit local override (user action) | `TLS_REQUIRED` + `v1Override{until}` | v1 allowed until expiry, visible indicator, audit record (§9); expiry value is D35, OPEN |
| `TLS_REQUIRED` + override | expiry or user cancellation | `TLS_REQUIRED` | back to the pure state; never extended automatically |
| any | Forget (local) | `NONE` | pin and **all** transport state deleted, active TLS and v1 connections closed (migration.md row 9; Durable Forget unchanged) |
| any | QR repair with a new key (`.replaced`) | `V1_ONLY` (as a new pair) | all transport state of the device reset; connections closed (row 10) |
| any | QR repair, same key (`.refreshed`) | unchanged | state kept (row 11) |
| any | pinned-key mismatch | `RECOVERY` (derived) | blocked until QR repair or Forget (row 12) |
| any | own identity lost / reset | `RECOVERY` (derived) | presents nothing on any transport (row 13) |
| any | the state store is unreadable, or the outcome of a write is ambiguous | **no automatic weaker state** | for gating, the pair is treated as if it **could be `TLS_REQUIRED`**: v1 for this pair is refused until the store is readable; TLS (authenticated by `tls.auth`) stays possible. This follows R4 and the existing precedent that an unreadable trust state means "nothing is trusted" (`Pairing.swift` `connectTrustedPeersIfNeeded`, N4). **PROVISIONAL**: the availability cost (v1 pairs that never migrated cannot use v1 while the store is unreadable) needs the owner's confirmation (OQ-R5) |

Rows of migration.md §3.1 not listed here (5, 6, 14-17) are unchanged. **Removed or changed:** row 1 (no `deadline`, no restriction), row 3 (deleted), rule R-ANN (superseded: no "TLS first, v1 only without a route" restriction, no deadline). What `TLS_ANNOUNCED` may change in dial *preference* (not security) is OPEN (OQ-R7).

### 4.3 When state is written, and failure of persistence

| Side | Moment of the write | If the write fails |
|---|---|---|
| Either | `TLS_ANNOUNCED`: when the announcement is received in the authenticated session | the state stays as it was; no security effect; the announcement may be repeated later |
| Dialer | `TLS_REQUIRED`: only after `ok` was received in the state "`auth_dialer` sent" (wire.md step 7), **before** the connection is declared connected | not connected, closed, retried through normal backoff |
| Acceptor | `TLS_REQUIRED`: after `auth_dialer` is verified and pin and revocation re-read, **before** `ok` is sent | `ok` is not sent, closed |

Store (migration.md §5): a separate Keychain item on the Mac, a separate preferences file on Android written with `commit()` and its result checked, keyed by (deviceId as UUID value, SHA-256 of the identity key). Whether a stored `TLS_ANNOUNCED` is the persistent form of the declaration, and how it is restored after a restart, is **OQ-R3 (OPEN)**: this plan requires only that the difference between declared and verified survives a restart; the store layout is not decided.

### 4.4 Crash or interruption during a transition

Under the write order of §4.3 (states shown as acceptor / dialer; the dialer is in `TLS_ANNOUNCED` when it has recorded the peer's declaration):

| Crash or loss | Acceptor | Dialer | Consequence |
|---|---|---|---|
| before the acceptor's write | `TLS_ANNOUNCED` | `TLS_ANNOUNCED` | nothing happened; retry |
| after the acceptor's write, before `ok` reaches the dialer | `TLS_REQUIRED` | `TLS_ANNOUNCED` (no `ok`, no write) | the acceptor refuses v1 from this device (row 6). The dialer is not restricted but will be refused on v1; the pair recovers **only through a TLS connection**, so it depends on the dialer trying TLS (OQ-R7). Fail-closed, **not** self-healing |
| dialer received `ok`, crashed before its write | `TLS_REQUIRED` | `TLS_ANNOUNCED` | same as the line above |
| the dialer's write fails | `TLS_REQUIRED` | `TLS_ANNOUNCED` | connection closed; same |
| the process dies **during** a write (outcome unknown) | per store content | per store content | on restart the store is read: a readable `TLS_REQUIRED` stands; a readable older state stands; an unreadable or inconsistent record follows the last row of §4.2 (no weaker state chosen) |
| both written | `TLS_REQUIRED` | `TLS_REQUIRED` | consistent |

Always true: **a side in `TLS_REQUIRED` never falls back to v1**; the restart keeps the difference between declared and verified (provided the store is readable); no step weakens a `TLS_REQUIRED` side. **Not guaranteed:** liveness of an asymmetric pair, the durability of a write across process kill (to be measured, not assumed), and consistency of the two devices at any instant (they cannot write atomically).

### 4.5 Status of the earlier open items

| Item | Status |
|---|---|
| OQ-R1 (role of `TLS_ANNOUNCED`) | **RESOLVED by R1** (informational, non-restrictive) |
| OQ-R2 (deadline transition) | **RESOLVED by R2** (no time-based transition; D35 stays OPEN for the end of v1 and the override expiry only) |
| OQ-R3 (persistent restore of declared support after restart) | **OPEN** (store layout, withdrawal of a declaration, restoring from backup) |
| OQ-R4 (acknowledgement that a TLS announcement was received) | **OPEN**: the sender cannot know whether the peer recorded it |
| OQ-R5 (restoring an old store; unreadable-store availability cost) | **OPEN / UNVERIFIED** |
| OQ-R6 (acknowledgement of `ok`; earlier numbered OQ-R4 in revision 2) | **OPEN**: adding it is a wire change (D-C3) |
| OQ-R7 (new, found while correcting: what triggers the first TLS attempt and the dial preference for `V1_ONLY` / `TLS_ANNOUNCED`; the undefined row `V1_ONLY` + `tls.auth` success) | **OPEN, BLOCKING C7**. Without a dial policy no pair can reach `TLS_REQUIRED`; this is a behaviour question, not a security rule |

**Analysis needed before C6 and C7** (proposed, not done): an executable model of the table in 4.2 over both devices and every crash point of 4.4, measurements of Keychain and preferences durability after process kill at each write, and the owner's answers to OQ-R3, OQ-R5 and OQ-R7.

## 5. Announcing TLS in v1 `features.update` (D-C6)

Proposed structure (**PROVISIONAL**, not yet in any code; written into `docs/protocol.md` as a planned additive field):

```
features.update plaintext (encrypted with the session key, as today):
{ "version": 1,
  "features": { "<feature>": <bool>, ... },     // unchanged
  "transports": ["tls13-v1"] }                  // NEW, optional, top level only
```

Rules: optional; absent means "no announcement"; at most 8 entries, each a printable ASCII string of at most 32 characters; unknown entries are ignored; a malformed `transports` is ignored (it is a hint and never fails the session). It is **not placed inside `features`** because both decoders reject or fail on non-boolean values there (see below). The field carries **only the declaration** "this device supports `tls13-v1`": no key, fingerprint, port, endpoint or signature (the port travels in the unsigned TXT `tls`). It is **not an authentication message** and not proof that TLS works. Receiving it may set only the informational `TLS_ANNOUNCED` (§4.2) and **never** leads to `TLS_REQUIRED`; only a successful `tls.auth` does. It travels only inside the already authenticated and encrypted v1 session; the same declaration in any unauthenticated place is ignored.

Compatibility evidence:

| Peer | Evidence | Status |
|---|---|---|
| Mac (current source, `FeatureStatePayload{version, features:[String:Bool]}` decoded by `JSONDecoder`) | scratch script on this Mac (same shape, not the production type): an extra top-level key is **ignored**; a non-Bool value **inside `features` fails** | executed, **scratch shape only**; C6 must run it against the production type |
| Android (current source, `receiveFeatureState`: `JSONObject`, reads `version` and the known keys of `features`) | source reading only | **source evidence, not executed** |
| Both decoders in the shape above since commit `335f8a3` (2026-08-15) | `git show 335f8a3` | source |
| **Builds older than 2026-08-15, or any build outside this history** | not examined | **UNVERIFIED; BLOCKING for C6 if such builds are in the field** (owner: which builds exist?) |
| New peer talking to an old peer | the old peer never sends `transports`; the new peer treats "absent" as no announcement | by construction; test required |

Required tests (C6): old-format payload into the new decoder, new payload into the old decoder (both platforms, using fixtures of the old decoders), malformed/oversize/duplicate `transports`, announcement before and after `CONNECTED`, and **an announcement changes at most the informational state: no allowed transport changes, no path to `TLS_REQUIRED`**.

## 6. Leaf rotation (D-C7)

- A new throw-away leaf is created **at TLS listener start**, then **rotated every 24 h**; certificate validity stays a technical parameter (the verify policy ignores it) and is never used as authentication or trust.
- Existing connections keep the leaf they were established with; **rotation does not close them**. New connections use the current leaf. The old leaf is released when its last connection closes.
- Rotation never touches the long-term hardware-backed identity key. No claim of key zeroing is made.

Tests (C9): concurrent rotation and connect (single-flight creation, one identity); rotation failure keeps the previous leaf and reports a typed error (no listener without a leaf); an in-flight handshake is not broken by rotation; old leaf released only after the last connection; timer drift and suspend/resume (the 24 h is monotonic time, not wall clock); expired certificate boundary; no key bytes in logs.

## 7. Retry and the scheduler (mapped; C3 design waits for this)

| Item | Mac | Android |
|---|---|---|
| Owner of retry | `Pairing.swift`: `scheduleReconnect` (`:5176`), `connectTrustedPeersIfNeeded` (`:5096`), `scheduleConnectionTimeout` (`:5218`), `ReconnectPlanner.discoveryDialTargets`, `PeerDialsFallback` (`Reliability.swift`) | `PairingCoordinator.kt`: `scheduleReconnect` (`:5229`), `reconnectJobs` map, `ReconnectPlanner` (`DeviceCore.kt:756`), `reconnectDelayMillis` (`Reliability.kt:37`) |
| Backoff | `min(2^attempt, 30)` seconds plus random jitter below 1 s, attempt counter per device; rotates through the device's endpoints | `reconnectDelayMillis(attempt)`; **not read in detail**, equality with the Mac values is UNVERIFIED |
| Cancellation | per-device `reconnectWork[deviceID]` cancelled on re-schedule and forget; the work item re-checks `isBusy` and `trustedDeviceIDs` when it fires | `reconnectJobs.remove(id)?.cancel()` on connect, forget and reset (`:1188`, `:1270`, `:1282`, `:1435`) |
| Who dials | the lower deviceId dials from discovery; the other waits, then dials once after a grace (`peerDialsFallbackGrace`) | same planner |
| One session per device | `PeerSessionManager` (`DeviceCore.*`): pending sockets, one session per `deviceId`, lower-id tie-break | same |
| `RetryShadow` | **an observer, not the scheduler**: `diagnostics/*/RetryShadow.*` feeds real observations to candidate policies and records comparisons; "a shadow failure must not reach the connection code". It is not an authority and C3 must not use it as one. | same |

Findings and open points for C3 (**not designed yet**):
1. In the code read (`scheduleReconnect`) the backoff takes **no error classification**: every failure leads to the next attempt unless the device is not trusted or is busy. A permanent failure (invalid signature, pin mismatch, forgotten, pending revocation, unsupported platform, protocol violation) therefore needs a new input to this scheduler; Phase A's planner distinguishes them but is not connected. Other call paths were not read exhaustively: **UNVERIFIED**.
2. A late result of an older attempt: Mac relies on re-checking at fire time; whether a **late failure/result can re-arm retry after a permanent failure or a cancel** is not proven in either file and needs a model test (C3/C5).
3. TLS attempts must be one more kind of dial under the same per-device guard (`isBusy`, `reconnectWork`/`reconnectJobs`) so TLS and v1 attempts to one device never run together.
4. P9 values are **design inputs only**; they become configuration after a check against this real lifecycle (several devices behind one NAT address are the main case: per-source limits count in-flight attempts and failures, never "devices").

## 8. Older platforms and how they are verified

> **HISTORICAL for Android (superseded by D-P1, 2026-12-11).** The Android API 26-30 verification strategy below no longer applies: those versions are not supported and the Android availability gate and manifest override were removed (section 16). The macOS 13/14 statements remain valid.

Android `minSdk` stays 26, the TLS module needs API 31+ (D-C1); macOS app target stays 13, TLS needs 15+ (D-B1).

Verification strategy (C1 and C11):

| Step | Status |
|---|---|
| 1. Emulator API 26-30 | **not available here**: no `emulator` binary and no system images are installed in `~/Library/Android/sdk` (only `build-tools`, `platform-tools`, `platforms`); `sdkmanager`/`avdmanager` exist (`/opt/homebrew/bin`). Installing an emulator and images is a large download and an owner action. **UNVERIFIED until done.** |
| 2. Automated tests of the runtime availability gate | planned (C1) |
| 3. Explicit test that no API 31 class is loaded before the gate | planned (C1); a JVM/Robolectric test can show which classes the gate touches, **but does not prove class loading on a real older Android runtime** |
| 4. Manifest merge and resulting APK (`tools:overrideLibrary`, `aapt2 dump`, lint `NewApi`) | planned (C1); build-time evidence |
| 5. App start on API 26-30 without a crash from the TLS module | needs step 1 or a device; otherwise **UNVERIFIED** |
| macOS 13/14: app still runs, TLS refused with a typed error, no socket | needs a Mac or VM with macOS 13/14: none here. Until then the documentation says **"unit-tested through an injected availability flag; not tested on macOS 13/14"** |

If step 4 or 5 cannot be shown, variant B (raising `minSdk`) is presented to the owner; `minSdk` is not changed automatically. Unit tests are never labelled hardware or runtime coverage.

## 9. Override for devices without TLS (explicit, bounded, visible, auditable, never automatic)

migration.md row 8 provides `v1Override{until}`. Requirements for any implementation: set only by an explicit local user action; always with an expiry (the value is part of D35, **OPEN**; no default is invented); a persistent visible indicator while active; an audit record (device, time, expiry, who/what set it) that survives restart and is deleted with Forget; returns to the pure state at expiry; **no code path sets or extends it automatically**; failing to write the record means the override is not active. **UNVERIFIED:** whether the existing UI and diagnostics layers can show an indicator and keep an audit record without new infrastructure; C7 starts with checking that and records the answer as an open question if it cannot.

## 10. Security invariants (each needs a test or a source citation before it is claimed)

- A `SecureChannel` exists only after a successful `tls.auth` (Phase A: `fileprivate` initializer, source-scan test).
- Before authentication no application layer and no application byte is reachable.
- TXT discovery is not a source of identity or trust.
- The TLS certificate is not a long-term device identity; trust is checked against the pinned hardware-backed identity key.
- `TLS_REQUIRED` never returns to v1 automatically.
- Pending revocation blocks new TLS connections and signatures; Forget closes active TLS connections.
- No automatic fallback and no silent downgrade; no resumption, tickets or 0-RTT (configured now; observed only in C11); identity keys, QR, Trust Registry, primitives and `tls.auth` wire unchanged; no test bypass in production code.

## 11. Milestones and dependencies

```
C0 baseline (done: e1cf4fc)
 └─ C1 availability gate (Mac, Android variant A)
     └─ C2 lifecycle seam + ports (TLS registry, PinDirectory/RevocationView/IdentitySigner adapters)
         ├─ C3 listener/dialer, admission, retry (test harness only; needs §7 findings)
         │    └─ C4 tls.auth wiring, structural enforcement, negative tests
         │         └─ C5 Durable Forget integration
         ├─ C6 state store + pure state machine + announcement field   [BLOCKING: OQ-R3, OQ-R5, OQ-C1 if old builds exist]
         │    └─ C7 state wiring + override                           [BLOCKING: OQ-R7, OQ-R3]
         └─ C8 discovery (TXT tls, PeerEndpoint.transport)
C9 leaf rotation (needs C2)
C10 production switch behind one explicit flag, default off (needs C4, C5, C7, C8, C9)
C11 evidence: captures, 4-way integration, hardware, macOS 13/14, API 26-30
C12 v1 removal: NOT Phase C (needs D35 and C11)
```

| M | Content | Expected files (new unless noted) | Main tests |
|---|---|---|---|
| C1 | `@available(macOS 15.0, *)` on public entries; one `TlsTransportAvailability` (Mac: macOS 15; Android: `SDK_INT >= 31`); Android manifest merge (`tools:overrideLibrary`), API 31 classes only behind the gate | `platform/*/tls-transport/**`; a gate class and a manifest override in the app (`android/app/src/main/AndroidManifest.xml`, edited) | §8 steps 2-5 |
| C2 | `TlsConnectionRegistry` (one TLS session per deviceId, lower-id tie-break with `PeerSessionManager`, Forget hook); adapters of `PinDirectory`, `RevocationView` onto `MacTrustRegistry` / Android registry and ledger; `IdentitySigner` over `signNonInteractive` | new files beside `DeviceCore.*`; no edit of `Pairing.swift` / `PairingCoordinator.kt` yet | registry races; adapters against the real registries |
| C3 | listener and dialer (not started in production): `ListenerAdmission` before the handshake, hello and handshake timeouts, `SigningBudget`, reservations released exactly once on success/error/cancel; capacity for pinned peers; NAT rule (§7); error classification into the real scheduler | `platform/*/tls-transport/**` | leaks, double release, races, budget exhaustion, many devices behind one address, slowloris, late results (§7 point 2) |
| C4 | `TlsAuthenticator` over the adapter facts; the router is reachable only from `AuthOutcome.authenticated` | tls-transport + a thin seam | bytes before/during/after failed auth; forged identity, wrong deviceId/role/exporter, replay, tamper, unknown peer, pending revocation; vectors green |
| C5 | pending revocation blocks connect/accept/sign; Forget closes live TLS and cancels handshakes; Forget × handshake race | thin hooks next to `TrustLifecycle` / `DeviceForget` | injected-order race tests; `DurableForgetTests` unchanged |
| C6 | state store, pure ratchet machine, `transports` field (§5) | `core/connection/**`, store adapters | every transition row, none reachable from a network event alone, failed write = no connection, forget by prefix, old/new decoder fixtures |
| C7 | ratchet wired to transports; override (§9) | minimal call-site edits in `Pairing.swift`, `PairingCoordinator.kt` behind small adapters | state × event × crash-point matrix |
| C8 | TXT `tls`, `PeerEndpoint.transport`, presence merge | `Discovery.swift`, `NsdDiscoveryService.kt`, `DeviceCore.*` (edited) | TXT parse cases, old peers, forged TXT |
| C9 | leaf rotation (§6) | `platform/*/tls-transport/**` | §6 tests |
| C10 | switch behind one explicit flag, default off | call sites of C7 only | existing suites green with flag off |
| C11 | evidence | `hardware-tests/` | packet captures (no NewSessionTicket, no resumption, no early data), Mac→phone and phone→Mac in both roles, real Secure Enclave and Samsung SM-S918B, macOS 15+, macOS 13/14, API 26-30 |

## 12. Risks of the V1 → TLS migration

1. A pair stays below `TLS_REQUIRED`, and as weak as v1, until a TLS connection authenticates; nothing time-based forces it (R2). Phase C builds the mechanism; D35 (end of v1) is policy and OPEN.
2. An attacker who blocks the TLS port keeps a pair that is not in `TLS_REQUIRED` on v1 (no worse than today); after `TLS_REQUIRED` the same attack means no connection, never v1.
3. Asymmetric states after a crash (§4.4) are fail-closed but not self-healing unless the dialer tries TLS (OQ-R7).
4. Edits in 6848- and 5696-line files; mitigated by adapters, the flag and review of every diff.
5. Old builds and rollback: a rolled-back peer cannot connect to a `TLS_REQUIRED` pair; builds older than 2026-08-15 are not examined.
6. API 31 and macOS 15 floors exclude some devices from TLS permanently (override only).
7. Bootstrap-sensitive code without human cryptographic review (noted, not a blocker). `security-reviewer` and `code-reviewer` are recommended by `CLAUDE.md`; agents start only on the owner's explicit request.

## 13. Open and blocking questions

| ID | Question | Status |
|---|---|---|
| D35 | end of v1 and override expiry (no deadline transition exists, R2) | **OPEN** |
| D22 | confirm 42459 after the repository and Android-range check | **PROVISIONAL** |
| OQ-R1, OQ-R2 | role of `TLS_ANNOUNCED`; deadline transition | **RESOLVED** by R1, R2 (2026-12-11); kept for history |
| OQ-R3 | persistent restore of the declared TLS support after restart | **OPEN, BLOCKING C6** |
| OQ-R4 | acknowledgement that a TLS announcement was received | **OPEN** |
| OQ-R5 | restoring an old store; availability cost of the unreadable-store rule | **OPEN / UNVERIFIED** |
| OQ-R6 | acknowledgement of `ok` (a wire change) | **OPEN** |
| OQ-R7 | first-TLS-attempt trigger and dial preference; `V1_ONLY` + `tls.auth` success undefined | **OPEN, BLOCKING C7** |
| OQ-C1 | builds older than 2026-08-15 in the field | **UNVERIFIED, BLOCKING C6 if they exist** |
| OQ-C2 | emulator API 26-30 and a macOS 13/14 machine | Android part **MOOT** (D-P1: API 26-30 unsupported); the macOS 13/14 machine part stays **UNVERIFIED** |
| OQ-C3 | override indicator and audit record without new infrastructure | **UNVERIFIED** |
| OQ-C4 | error classification into the real scheduler; late-result race | **UNVERIFIED**, C3 |
| D24 / D24a | born-TLS and QR version | **OPEN**, outside Phase C |

## 14. Entry conditions for C1

Phase B committed (done). This plan committed after the owner's approval. An owner choice of how API 26-30 is exercised (emulator with installed images, a device, or only Robolectric, which is labelled as proving less). C1 changes no production behaviour; C6 does not start before OQ-R3, OQ-R5 and OQ-C1 are answered, and C7 not before OQ-R7.

## 15. C1 result (2026-12-11): PASS WITH LIMITATIONS

> **Amended later the same day (section 16).** The Android half of this result (gate, `@RequiresApi`, `tools:overrideLibrary`, the API 26-30 limitations and risk 1 below) is **historical**: D-P1 raised the floor to API 31 and removed them. The macOS half (gate, `@available`) is unchanged.

Implemented in `platform/*/tls-transport` and two lines of the Android app build (not yet committed when written). The V1 production path is unchanged: nothing in the app calls the new modules; the only app edits are the module dependency in `android/app/build.gradle.kts` and `<uses-sdk tools:overrideLibrary="dev.bridgey.core.tlstransport"/>` in the manifest.

**Gate.** macOS: `TlsTransportAvailability.evaluate(majorVersion:)` (pure), `TlsTransportGate.enter()` (one runtime check, returns a `TlsTransportEntry` token or `TlsTransportUnavailable`; the gate file imports only Foundation); every other public declaration is `@available(macOS 15.0, *)`. Android: `TlsTransportGate.evaluate/check/isSupported` (`@ChecksSdkIntAtLeast(31)`); every other public declaration is `@RequiresApi(31)`; the gate class references only `android.os.Build` and its own nested types.

**Evidence by kind.**

| Kind | Result |
|---|---|
| Hardware (Samsung SM-S918B, Android 17, API 37) | 9/9 device tests, including `DeviceGateTest` (gate admits the device) |
| Automated, this Mac (macOS 27) | `TelunTlsTransportTests` 33/33, `TelunTlsAuthTests` 112/112, `BridgeyMacTests` 1163/1163 |
| Automated, host JVM | `:core:tls-transport` 30/30, `:core:tls-auth` 110/110, `:app` 1094/1094 |
| Build | `:app:assembleDebug`, `:core:tls-transport:assembleDebugAndroidTest`, `:app:minifyReleaseWithR8` succeed; merged manifests (debug and release) and the debug APK declare `minSdkVersion 26`; macOS package target stays macOS 13 |
| Build-time enforcement | without the override the manifest merge fails (`minSdkVersion 26 cannot be smaller than version 31 declared in library [:core:tls-transport]`); with it, it passes. A temporary lint probe in the app: an unguarded call is `NewApi` "requires API level 31", a call behind `TlsTransportGate.isSupported()` is not (probe deleted). Code built for macOS 13 that calls the factory without `#available` does not compile (scratch caller) |
| Static (class files, manifests) | the only API 31 symbol, `SSLSockets.exportKeyingMaterial` (`api-versions.xml` of android-36: class since 29, this method since 31), appears in `AndroidPlatformTls` alone, which no other class references; the gate class lists no other TLS class; the app's merged manifests name no component, provider or initializer of the TLS modules; no `META-INF/services` entry and no reflection in them |
| R8 release | the release `classes.dex` contains **no** reference to `core/tlstransport` or `core/tlsauth` (R8 removed the unreferenced classes); the debug APK contains them (98 and 359 references) but nothing calls them |

**NOT VERIFIED (runtime).** (1) App start and class loading on **Android API 26-30**: no emulator and no such device; the debug APK carries `AndroidPlatformTls`, which on API 29-30 names a missing method and on 26-28 a missing class. Android's verifier normally defers such a failure to the first load of that class, which nothing triggers, but that is **expected behaviour, not observed here**. (2) **macOS 13 and 14** at run time: no such machine; the refusal is tested through the version argument and by compilation. (3) Other Android vendors and API levels 31-36: only API 37 was run.

**Limitations and risks found by the audit** (none blocks C1):

| # | Finding | Severity |
|---|---|---|
| 1 | `tools:overrideLibrary` silences the build's own minSdk check for **all** future API 31 use by this module. The replacement is `@RequiresApi(31)` plus lint, which works (probe) but `:app:lintDebug` already fails on 40 `NewApi` errors in unrelated app files, so lint is **not a gate today**. Without a lint baseline or a targeted check, an unguarded call added in C2+ would not stop the build | Medium |
| 2 | The debug APK includes the TLS classes (R8 removes them in release while nothing references them; when C2+ references them, R8 will keep the reachable ones). Runtime behaviour on API 26-30 for those classes is unverified (above) | Low now, to re-check in C2 and in C11 |
| 3 | Module lint at minSdk 31 reports `ObsoleteSdkInt` for the `@RequiresApi(31)` annotations (10 warnings) and `TrustAllX509TrustManager` for the accept-any policy (7 warnings; intended by wire.md section 2, trust rests on `tls.auth`). The annotations are needed by consumers and must not be removed on that basis | Info |
| 4 | `ExporterUnavailable` handling is unaffected, but the Phase B claim "API 31 for the exporter" is now documented against `api-versions.xml` | Info |

C2 starts only after the owner accepts finding 1 or chooses a remedy (lint baseline, or a targeted lint check of the module's `@RequiresApi` surface); this is a proposal, not a decision.

## 16. Platform floor: Android 12+ (D-P1, 2026-12-11)

Product decision: the official release supports **Android 12 (API 31) and newer only**; **Android 8-11 (API 26-30) are not supported platforms**, with no fallback, compatibility mode or alternative transport. The decision concerns the official release, not every historical experimental build (the experiment modules `hw-key-auth-spike` and `tls-exporter-spike` keep their own `minSdk`). **Unchanged:** the macOS deployment target stays macOS 13, the macOS TLS transport still needs macOS 15+ (D-B1), V1 transport, QR pairing, Trust Registry, identity keys, Durable Forget and the state machine of section 4.

What changed on Android: `minSdk` 31 for the app, `:core:discovery`, `:core:tls-auth` and `:core:tls-transport`; `tools:overrideLibrary` removed; the Android `TlsTransportGate`, its tests and the `@RequiresApi(31)` annotations removed (redundant at a common floor); a static test (`PlatformFloorTest`) now checks the floor of the four modules and the absence of an override; manifest permissions `BLUETOOTH`, `BLUETOOTH_ADMIN` and `WRITE_EXTERNAL_STORAGE` (dead from API 31) removed; legacy Android 8-9 file saving (`LegacyDownloads`, the `legacyFile` branch, the storage permission prompt, the `Download/Telun` FileProvider path) removed; API 26-30 branches removed from calls, notifications and phone apps. CI (`ci.yml`) and the release verification workflow check `minSdkVersion:'31'` of the APK with `aapt2` and CI now also runs the TLS module tests.

Left in place on purpose (out of scope of that change): KVM input, screen sharing and `IdentityKey.kt` still contain API-level conditions that are always true at API 31 (lint reports them as `ObsoleteSdkInt`); other already-constant checks elsewhere (for example BLE permission helper, camera ring, files UI helpers, handoff, telemetry) were not part of the cleanup either. They are harmless and are a candidate for a later, separate cleanup.
