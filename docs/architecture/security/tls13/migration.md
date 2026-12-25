# Migration, negotiation, downgrade protection, forget and recovery (revision 2)

> **SUPERSEDED (2026-12-13, clean cut; recorded 2026-12-25).** This document designed the coexistence and migration from V1 to TLS. The V1 transport was removed without a migration, so there is no
> `V1_ONLY → TLS_ANNOUNCED → TLS_REQUIRED` ratchet, no capability announcement, no override and no port 42459 in the code. Read this file
> as design history; where it differs from [decisions.md](decisions.md), [wire.md](wire.md) or [pairing-tls.md](pairing-tls.md), those apply.


Status: PROPOSAL, revised for review findings R4 and R6 (see [remediation.md](remediation.md)). Decision IDs refer
to [decisions.md](decisions.md). Tags: **[V]** verified · **[P]** proposed · **[U]** unknown · **[S#]** spike (§7).
The properties below are claims for review; none is established until the security-reviewer and the human
cryptographic review have examined them.

## 1. Starting point [V]

- v1 has no version negotiation on TCP; `docs/protocol.md` `core.hello` is future design; the discovery TXT `version` is
  advisory and attacker-controlled.
- Both ends listen and dial; port 42458 serves v1 and QR pairing.
- v1 identifies the connecting device by an unauthenticated deviceId in `pairing.offer` before authentication (SV2-F9,
  known). Any v1 rule keyed on a deviceId is therefore a filter on a claim, not on an identity.
- `RecordLayerV2` exists but is on no wire.
- Owner decision 2026-11-26: TLS work starts after `develop` is merged to `main` following the beta hardware test.

## 2. Coexistence design [P]

1. TLS listens on a separate fixed port, or ALPN on 42458 (D22 OPEN, [S8]). v1 stays untouched on 42458.
2. A **pairing listener** exists only during an active QR offer ([pairing.md](pairing.md) §3.1). It is the only place
   where an unpinned peer may speak, and the only place QR repair and Reset-identity recovery run, whatever the
   ratchet state. The ratchet therefore never blocks repair.
3. A TLS-capable device announces `transports: ["tls13-v1"]` inside an authenticated v1 session (extend `features.update`,
   which is already encrypted and authenticated; old peers ignore unknown optional fields, `docs/protocol.md` "Compatibility").
   For new pairs the capability is carried in the signed pairing messages ([pairing.md](pairing.md) §3.3).
4. No unauthenticated fallback. No application byte on any transport before the peer is authenticated.

> **Superseded in part (2026-12-11, owner rules R1-R4).** In this section the following is **no longer valid for Phase C**: the restrictive meaning of `TLS_ANNOUNCED`, rule **R-ANN**, the `deadline` and transition **row 3** (`TLS_ANNOUNCED` → `TLS_REQUIRED` by deadline), row 1's `deadline`, the §3.2 lines and the clock-manipulation line that depend on a deadline, and the M5/T9 mentions of a deadline. They are kept below as the record of revision 2. The valid transition table is **§9**. In Phase C `TLS_ANNOUNCED` is an informational, non-restrictive record, and `TLS_REQUIRED` follows only a successful `tls.auth`.

## 3. State model

Per paired device, persisted outside the pin record (§5):

| State | Meaning | Persisted | Transports allowed on the normal listeners |
|---|---|---|---|
| `NONE` | no pin (also: forgotten) | no record | none (only the pairing listener during an offer) |
| `V1_ONLY` | the peer never announced TLS | yes | v1 |
| `TLS_ANNOUNCED` | **migration in progress**: the peer announced TLS inside an authenticated v1 session; no TLS success yet | `since`, optional `deadline` | TLS first; v1 only under rule R-ANN below |
| `TLS_REQUIRED` | a TLS session authenticated, or the pair was born TLS | yes | TLS only |
| `RECOVERY` | derived, not stored: pinned-key mismatch (`.blocked` by `ConfirmGate`), own identity lost (`MacIdentity.Status`, `IdentityLifecycle` `LOST`), or an unauthenticated "forgotten there/identity lost" hint is on screen | derived from existing sets (`blockedDeviceIDs`, `peerIdentityLostDeviceIDs`, `forgottenThereDeviceIDs`, identity status) | none, except the pairing listener |
| overlay `v1Override{until}` | an explicit local user action, "allow the older connection for this device" | yes, with expiry (OPEN D35) | v1, in addition |

Rule **R-ANN** [P]: in `TLS_ANNOUNCED` a device (a) always tries TLS first; (b) dials v1 only when it has no TLS
route to the peer (not "TLS failed after connecting": an attacker causes that), and only before `deadline`; (c)
at `deadline` the pair becomes `TLS_REQUIRED` whether or not a TLS session ever succeeded, and the UI shows a
failure with the override action. Without a deadline (D35 OPEN, the alternative) `TLS_ANNOUNCED` is exactly as
weak as v1, indefinitely. The recommended default is a deadline, whose length the owner sets. The window is
quantified only by that value; no number is proposed here.

### 3.1 Transition table [P]

| # | From | Event | Guard | To | Effects |
|---|---|---|---|---|---|
| 1 | `V1_ONLY` | authenticated announcement | inside an authenticated v1 session | `TLS_ANNOUNCED` | set `since`, `deadline` (D35) |
| 2 | `TLS_ANNOUNCED` | TLS authentication succeeds | pinned identity verified | `TLS_REQUIRED` | commit state before declaring connected (§5); fail closed if the write fails |
| 3 | `TLS_ANNOUNCED` | `deadline` reached | — | `TLS_REQUIRED` | UI: visible failure if no TLS session ever succeeded; offer override |
| 4 | `V1_ONLY`/`TLS_ANNOUNCED`/`TLS_REQUIRED` | new pairing completes, both list `tls13-v1` | QR bootstrap, signed capabilities | `TLS_REQUIRED` (born TLS) | no v1 session is ever needed |
| 5 | none | new pairing completes, peer lacks `tls13-v1` | QR v1 on the v1 port | `V1_ONLY` | coexistence only |
| 6 | `TLS_REQUIRED` | v1 handshake attempt from this deviceId | always | `TLS_REQUIRED` | close before any key work; no state change; counted locally; never "accepted as v1" |
| 7 | `TLS_REQUIRED` | TLS failure of any kind | any | `TLS_REQUIRED` | no fallback; local diagnostic reason; reconnect through the normal backoff |
| 8 | `TLS_REQUIRED` | user override | explicit local action | `TLS_REQUIRED` + `v1Override{until}` | v1 allowed until expiry; visible indicator; expiry returns to the pure state |
| 9 | any | forget | local action or `forget(deviceID:)` (Mac) / `forget(deviceId)` (Android) | `NONE` | delete pin and **all** transport state, BLE admission key, close TLS/v1/BLE/secondary connections (§6) |
| 10 | any | QR repair `.replaced` (new key) | QR Accept | per row 4 or 5 | **reset all transport state of the device**, delete the old admission key, close connections |
| 11 | any | QR `.refreshed` (same key) | QR Accept | unchanged | keep state |
| 12 | any | pinned-key mismatch seen | `ConfirmGate` → `.blocked` | `RECOVERY` | block; the pin does not change; exit only by QR repair (row 10) or forget (row 9) |
| 13 | any | own identity lost / Reset identity | `MacIdentity` recovery state, `IdentityLifecycle` `LOST` | `RECOVERY` | present nothing on any transport; exit via the user's Reset and QR repair on every peer |
| 14 | any | unauthenticated "forgotten there" hint | TLS alert, `paired:false`, `pairing.cancel` status | unchanged | **display only**; no state change, no auto-forget; local deny-list stops prompt loops |
| 15 | any | app data cleared / uninstall (local) | — | `NONE` locally | the peer keeps its pin and state; if it dials it meets an unknown peer; recovery is the QR path |
| 16 | `TLS_REQUIRED` | an older build rewrites the pin record | rollback | `TLS_REQUIRED` | the separate marker (§5) is untouched by that build; fail-closed |
| 17 | any | state-store write fails | — | unchanged, **connection not established** | fail closed, as QR R3-7 already does for a failed pin write [V] |

No transition goes from `TLS_REQUIRED` to a weaker state except rows 8 (override, expiring) and 9/10 (forget,
re-pair), all explicit and local. No row is triggered by a network event alone.

### 3.2 Failure scenarios

| Scenario | Outcome |
|---|---|
| Attacker blocks the TLS port while the pair is `V1_ONLY` or in `TLS_ANNOUNCED` before `deadline` | stays on v1 at today's level (F3–F6 against v1); the window is the deadline; no worse than today |
| Same attack after `TLS_REQUIRED` | no connection; visible failure; override only by explicit local action |
| Final TLS flight dropped: one side ratchets, the other does not | benign: v1 still requires the identity signature; the second side ratchets on its next successful TLS |
| Peer app is rolled back to a build without TLS | `TLS_REQUIRED` pair cannot connect; UI shows why; user chooses override or waits; no silent downgrade |
| Peer Reset identity | pinned-key mismatch → `RECOVERY`; QR repair via the pairing listener resets state (row 10) |
| This device's identity lost | presents nothing; peers see `RECOVERY`-class closure; Reset identity and QR repair |
| Forgotten on one side only | the forgetting side rejects the peer as unknown; the other side shows a local hint (row 14) and keeps its pin until the user forgets; no revocation signal is trusted |
| App data cleared on one side | row 15; same as forgotten one-sided |
| Stale transport state after forget then re-pair | prevented by row 9 deleting all state and by the identity-hash key of the marker (§5) |
| State store write fails during ratchet | connection not established (row 17); retried on next connect |
| A v1 attacker claims a `TLS_REQUIRED` deviceId | row 6: closed before key work; the unauthenticated claim cannot change any state |
| Clock or timer manipulation of `deadline` | `deadline` is compared with the wall clock; changing the clock can advance the transition to `TLS_REQUIRED` (the safe direction) or delay it (equal to today's level) |

## 4. BLE state (parallel) [P]

`BLE_V1` → `BLE_NOISE_REQUIRED` on the first successful Noise authentication with that peer
([architecture.md](architecture.md) §7), with the same forget/repair/override/no-fallback rules and rows 6–17.
The BLE admission key (psk) is part of the per-device state and is deleted by rows 9 and 10.

## 5. Where state lives, and forget/recovery persistence (R6) [P unless tagged]

Verified facts [V]: Mac keeps all pins in one Keychain blob (`MacTrustRegistry`, `trusted-devices-v1`, Codable
`MacTrustedDevice`); `replacePin` rebuilds a replaced record via `MacTrustedDevice(id:name:identityKey:)`, so new
fields reset. Android keeps pins in `SharedPreferences` under `peer.<id>.<suffix>`; `AndroidTrustRegistry.remove`
deletes **only** the keys in `METADATA_SUFFIXES` (`name, identityKey, platform, deviceType, protocolVersion, lastSeen`);
`save`, `updateMetadata` and `remove` use `.apply()` (asynchronous), only `replacePin` uses `.commit()`.
**Update 2026-12-08 (integration with Durable Forget, N4):** this describes the state before N4. `remove` now deletes every `peer.<id>.*` key (any spelling of the id) with `commit()` and re-reads the store; `METADATA_SUFFIXES` is used by neither `remove` nor `replacePin` any more (`replacePin` rolls back every key of the device after a failed commit).
A Codable struct re-encoded by an older build silently drops fields it does not know.

Design:

1. **The generation counter is removed.** Under I-B there is no persistent TLS identity state; under I-C the leaf is
   per-launch with validity ≤ `Vmax`. A counter that peers must keep and issuers must persist can lock a pair out
   when the issuer loses it, and forces forget plus re-pair (contradicting D04).
2. **Separate store.** Transport state lives in its own store keyed by `(deviceId as UUID value, SHA-256(identity public key))`:
   a separate Keychain item on the Mac, a separate preferences file on Android. An older build neither erases it
   (it does not know it) nor carries it. The key includes the identity-key hash, so a record can never be applied to a
   different key (row 10 makes this explicit).
3. **Forget deletes by prefix.** The Android forget path must delete every key with the prefix of that device
   (`peer.<id>.` and the transport-state prefix), not a fixed suffix list, so a future field cannot be left behind. The
   existing `METADATA_SUFFIXES` pattern was the cause of the stale-state risk (review R6; fixed for the pin keys by N4, see the update above). The Mac forget deletes the
   whole record. Test: enumerate all keys after forget; none may contain the deviceId.
4. **Synchronous writes for security state.** Ratchet and admission-key writes on Android use `commit()` and check the result;
   a failed write means the connection is not established (row 17). The Mac checks the `SecItem` result (the existing
   `saveTrust` failure handling in `completeIfConfirmed` is the model [V]).
5. **UUID-value keys.** State is looked up by UUID value, not spelling (QR §4.3 "Identifier canonical form" [V]);
   a case-variant duplicate is rejected.
6. **Stale marker after an older-build forget.** If an older build forgets a device (and does not know the marker),
   the marker survives. It is keyed by identity-key hash: a re-pair with the same key finds `TLS_REQUIRED` (safe, may
   need the override if the peer is old); a re-pair with a new key finds no match and starts clean.
7. **Recovery is never silent weakening.** Every path that lowers a state is a row of §3.1 and is explicit and local.

[U] Whether Android "Clear data" removes or keeps the Keystore key and the `hadIdentity` flag (affects row 15
and `IdentityLifecycle`); not verified.

## 6. Forget and revocation semantics [P]

- Forget is local. It deletes the pin and all transport state, the BLE admission key, closes every connection to the
  peer (TLS control, video, input, v1, BLE, via the existing `sessionReset`/`ChannelLifecycle` teardown), and cancels
  reconnects. There is no remote revocation, no CRL and no server (local-first).
- The other peer learns by failing to connect or by a local hint (row 14); no unauthenticated signal changes state.
- A device that lost trust cannot be silently re-trusted: re-trust is the QR path only.
- Compromised or lost device: the user forgets it on the peer. Under I-C a minted credential lives until `Vmax`
  ([identity-model.md](identity-model.md) §3); under I-B nothing portable exists.

## 7. Spikes and milestones

Spikes: **S1** Mac Secure Enclave `SecKey` over Network.framework mutual TLS under current signing · **S2** Android
platform Conscrypt TLS 1.3 client authentication, Keystore-backed and in-memory keys, API 31/32/newest, Samsung and another vendor ·
**S3** exporter equality macOS / Android / OpenSSL · **S4** Mac TLS server and client with an in-memory identity, verify block,
TLS 1.3 forced, tickets off · **S5** (I-C only) strict-DER TBS extraction and certificate creation on both platforms ·
**S6** Noise interoperability Swift ↔ Kotlin including the psk modifier, cipher availability on API 31/32, GATT fragmentation ·
**S7** performance harness P1–P10 baselines · **S8** port versus ALPN · **S9** ticket/resumption/early-data verification by
packet capture and OpenSSL on both servers and both clients ([architecture.md](architecture.md) §4.1).

| ID | Milestone | Needs | Acceptance |
|---|---|---|---|
| M0 | Owner decisions D17, D19, D22, D24, D25, D35 recorded | S3, S9 | statuses updated; no silent promotion |
| M1 | Wire specification (`tls.auth`, pairing messages, Noise payloads, announcement, state store) | M0, S2–S6 | reviewable text with vectors |
| M2 | Transport adapter extraction (UP-2/UP-3), no behaviour change | — | existing tests green; `SecureChannel` seam exists |
| M3 | security-reviewer on M1 (re-review of this revision) | M1 | findings recorded |
| M4 | TLS control channel behind a flag; announcement; state store | M2, M3 | existing pair connects over TLS without re-pair; T1–T14 |
| M5 | `TLS_REQUIRED` ratchet, deadline, override, failure UI | M4 | T3, T9–T12 |
| M6 | Removal of forgeable control kinds (F5) | M4 | none remains |
| M7 | Video and input over TLS with the single-use token | M4, S7 | F6 closed; P3–P8 compared with baseline |
| M8 | Bootstrap pairing listener and QR flow ([pairing.md](pairing.md) §3) | M3 | QR hardware test; no unpinned peer on the normal listener |
| M9 | Mac↔Mac (D25) | M8, security-reviewer | TLN-0015 closed |
| M10 | BLE Noise with psk admission | S6, M3 | BLE hardware test; admission negative tests |
| M11 | Legacy retirement | M7, M8, M10 | §8 conditions |
| M12 | Human cryptographic review / narrow audit | M1 | recorded; not a blocker for M2–M11 (D29) |

## 8. Legacy retirement criteria [P]

All of: every responsibility in the T0 replacement matrix accounted for; all test-fleet pairs are `TLS_REQUIRED`
(none `V1_ONLY`); QR no longer needs the v1 `session_key`; BLE has retired its v1 handshake; regression and
hardware runs pass on both platforms; a release exists whose only role is "TLS, no v1 listener" and has been
through the beta channel. Short coexistence is recommended; the length is the owner's (D35).

## 9. Required tests

| ID | Test |
|---|---|
| T1 | pinned peer connects; unpinned device, wrong-key device, wrong role rejected before any application byte |
| T2 | tickets off, no resumption, no early data (capture and OpenSSL tests, [architecture.md](architecture.md) §4.1) |
| T3 | ratcheted pair: TLS port blocked, reset, delayed, garbage → no v1 attempt |
| T4 | malformed, oversize and re-encoded `tls.auth` / certificates (I-C), strict parsing, fuzzed |
| T5 | replay of a captured handshake or records fails; Noise cross-link replay fails |
| T6 | secondary channel: token reuse, wrong purpose, wrong peer, token of another session, expired token, unauthenticated first connection does not consume the accept |
| T7 | forget during an active session closes it and cannot be resumed; Reset identity then QR repair clears state (row 10) |
| T8 | Noise: shared vectors, wrong prologue/role/psk, truncated and reordered messages |
| T9 | transition table: every row, including write failure (row 17) and the deadline (row 3) |
| T10 | forget by prefix: no key containing the deviceId remains on Android; `commit()` result honoured |
| T11 | rollback: an older build rewrites the pin record; the marker survives; the pair stays `TLS_REQUIRED` |
| T12 | v1 attempt claiming a `TLS_REQUIRED` deviceId is closed before key work and changes nothing |
| T13 | bootstrap: an unpinned peer on the normal listener is rejected; the pairing listener accepts only `qrpair.*` and only during an offer |
| T14 | interop matrix Mac ↔ S23 on API 31 and the newest, both dial directions, TLS and BLE |

## 8. Notes of 2026-12-11 (Phase C planning; the text above is unchanged)

- D22: a separate TLS port is the working decision (42459, PROVISIONAL); section 2 item 1 stays as the original record.
- Owner rules of 2026-12-11 that differ from section 3.1: the announcement is informational only and **never** leads to `TLS_REQUIRED`, and `TLS_REQUIRED` follows only a **verified `tls.auth`**. Rows 1 and 3 were therefore recorded as in dispute (OQ-R1, OQ-R2); the owner resolved them the same day (R1, R2): see section 9.
- New pairs start in `V1_ONLY` in Phase C; row 4 (born TLS) needs the QR decisions D24 and D24a and is not implemented.
- The crash-point analysis of the two-sided write order is in phase-c-plan.md section 4.4; the statement "Final TLS flight dropped ... benign" in section 3.2 holds for safety (nothing becomes weaker) but not for liveness.
- Discovery: TXT `tls=<port>` (phase-c-plan.md section 3).

## 9. Valid transition table for Phase C (2026-12-11, normative; supersedes rows 1-3 and R-ANN above)

Rules R1-R4 and the full table with the security consequences are in [phase-c-plan.md](phase-c-plan.md) section 4. Summary:

| Current state | Event | New state | Security consequence |
|---|---|---|---|
| `NONE` | pairing completes (QR v1) | `V1_ONLY` | none |
| `V1_ONLY` | peer's TLS announcement in an authenticated v1 session | `TLS_ANNOUNCED` | none; informational, non-restrictive |
| `TLS_ANNOUNCED` | `tls.auth` succeeds | `TLS_REQUIRED` | v1 refused from now on; state written before the connection is declared connected |
| `TLS_ANNOUNCED` | time, deadline, pair age, D35 | unchanged | **no time-based transition** |
| `V1_ONLY` | `tls.auth` succeeds | not defined (OPEN, OQ-R7) | state unchanged until decided |
| `TLS_REQUIRED` | v1 attempt, TLS failure, TXT missing or forged | `TLS_REQUIRED` | no v1, no fallback |
| `TLS_REQUIRED` | explicit local override | `TLS_REQUIRED` + `v1Override{until}` | bounded, visible, audited |
| any | Forget / QR `.replaced` | `NONE` / `V1_ONLY` | all transport state deleted or reset |
| any | unreadable store or ambiguous write | no weaker state chosen | treated as possibly `TLS_REQUIRED` for gating (PROVISIONAL, OQ-R5) |

The notes of section 8 are updated by this section: OQ-R1 and OQ-R2 are resolved by R1 and R2. Rows 4-17 not named here keep their meaning, except that born-TLS (row 4) is not implemented in Phase C.
