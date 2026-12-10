# QR Pairing v2: state machine and lifecycle

Status: PROPOSED. It follows the v1 machines (`docs/QR_PAIRING_V1.md` sections 6.1, 6.2, 6.5, whose
Mac side is VERIFIED in `QrPairingResponder.swift`) and adds the TLS and listener states. Labels as
in [README.md](README.md).

## 1. Principles

1. One live pairing per Mac. One QR handshake at a time on the phone.
2. Everything in memory. A restart ends the pairing.
3. Every terminal state erases secrets and closes the pairing listener.
4. Nothing is written to a Trust Registry except at the write points (section 5).
5. Every timer uses a clock that counts system sleep (Mac: continuous clock; Android: elapsed
   realtime), never wall-clock time.
6. A mode (`new` or `repair`) is chosen locally before the offer or scan exists and never changes
   (v1 R2). The network cannot influence it.

## 2. Mac

```mermaid
stateDiagram-v2
    [*] --> IDLE
    IDLE --> SHOWING: local action "Pair New Phone" / "Re-pair"\nidentity available, RNG ok\npairing listener opened
    SHOWING --> SHOWING: M1 with wrong pid (reject, not counted)\nwrong binder (counted)
    SHOWING --> LOCKED: first M1 whose binder verifies\n(same step: lock)
    SHOWING --> ENDED: expiry 120 s, cancel, window closed,\nsleep, lock, 5 bad binders, identity change,\nforget of target, quit
    LOCKED --> AWAIT_PHONE_AUTH: M2 and M3 sent
    AWAIT_PHONE_AUTH --> AWAIT_USER: M4 verified,\nkey in M4 == TLS client key
    AWAIT_PHONE_AUTH --> ENDED: 15 s, any invalid message, close
    AWAIT_USER --> AWAIT_DONE: user accepts, M5 sent
    AWAIT_USER --> ENDED: decline, 120 s, invalidation
    AWAIT_DONE --> WRITING: M6 verified
    AWAIT_DONE --> ENDED: 130 s, any invalid message, close
    WRITING --> PAIRED: replacePin ok
    WRITING --> ENDED: replacePin failed
    PAIRED --> IDLE: window closed
    ENDED --> IDLE: window closed or "New Code"
```

Phase names in `QrPairingResponder.Phase` are `idle`, `showing`, `connecting` (LOCKED and
AWAIT_PHONE_AUTH), `confirm` (AWAIT_USER), `finishing` (AWAIT_DONE), `paired`, `ended(Outcome)`
(VERIFIED). The v2 additions are the listener actions and the TLS-level checks, shown above.

### 2.1 Transition table

| State | Event | Guard | Next | Effect |
|---|---|---|---|---|
| IDLE | local "Pair New Phone" or "Re-pair device" | identity available, RNG ok | SHOWING | create `pid`, `ps`, `fp`; open the pairing listener; show the QR; start the 120 s timer |
| SHOWING | TLS connection | at most N per address (admission) | SHOWING | TLS handshake; certificate checks; no application state yet |
| SHOWING | M1 | strict decode, offer not expired, `pid` match, not locked, point valid, binder valid | LOCKED | lock; cancel the generic connection timer; generate keys; send M2, M3 |
| SHOWING | M1 | wrong `pid` | SHOWING | `reject expired_or_unknown`, close, not counted |
| SHOWING | M1 | wrong binder | SHOWING or ENDED | `reject failed`, close, count; at 5 the offer ends |
| SHOWING | timer, cancel, sleep, lock, identity change, forget of target | | ENDED | close the listener; erase |
| LOCKED/AWAIT_PHONE_AUTH | M4 | decrypt, parse, signature, Finished, TLS key equals `IK_P`, mode rules R3, R4 | AWAIT_USER | prompt with the check code and the stored or sanitized name |
| AWAIT_USER | accept | | AWAIT_DONE | send M5 |
| AWAIT_USER | decline | | ENDED | `reject declined`, close |
| AWAIT_DONE | M6 | `DONE_P` valid | WRITING | `replacePin` with the expectation fixed after M4 |
| WRITING | result | `created`, `refreshed`, `replaced` | PAIRED | reset per-device state when `replaced`; end other sessions of that device; close the pairing connection; close the pairing listener |
| WRITING | result | `failed` | ENDED(`saveFailed`) | close |
| any locked state | closed socket, unexpected message, duplicate, timeout | | ENDED | `reject failed` where sendable, close |

### 2.2 Timers (v1 values, VERIFIED in `QrPairingResponder.swift:144` to `148`)

| Timer | Value |
|---|---|
| offer lifetime | 120 s |
| step timeout (AWAIT_PHONE_AUTH) | 15 s |
| user decision (AWAIT_USER) | 120 s |
| AWAIT_DONE | 130 s (the phone may be asking its user to confirm a replacement) |
| bad binders | 5 |

## 3. Phone

```mermaid
stateDiagram-v2
    [*] --> IDLE
    IDLE --> SCANNING: "Scan pairing code" / "Re-pair Mac"\nidentity available, camera permission
    SCANNING --> PRECHECK: valid v2 QR
    PRECHECK --> RESOLVING: mode checks pass
    PRECHECK --> FAILED: already paired with another key (mode new)
    PRECHECK --> SCANNING: other Mac (mode repair)
    RESOLVING --> CONNECTING: pairing endpoint found
    RESOLVING --> FAILED: 15 s
    CONNECTING --> AWAIT_RESP: TLS up, server SPKI hash == fp, M1 sent
    CONNECTING --> FAILED: TLS error, certificate mismatch
    AWAIT_RESP --> AWAIT_MAC_AUTH: M2
    AWAIT_MAC_AUTH --> AWAIT_DONE: M3 verified, M4 sent, code shown
    AWAIT_DONE --> CONFIRM_REPLACE: M5, repair, different key
    AWAIT_DONE --> FINALIZING: M5, pin written, M6 sent
    CONFIRM_REPLACE --> FINALIZING: user confirms, pin written, M6 sent
    FINALIZING --> PAIRED: first mTLS connection to the main listener succeeds
    FINALIZING --> FAILED: 15 s
    SCANNING --> IDLE: cancel
    AWAIT_RESP --> FAILED: reject, close, 15 s
```

The only change from v1 is the end: v1's FINALIZING waited for the Mac's first message in the old
session (`features.update`). In v2 it waits for a successful mTLS connection to the main listener,
which exists only if the Mac wrote its pin.

Timers (v1, DOCUMENTED): 15 s per step; 130 s in AWAIT_DONE; 120 s in CONFIRM_REPLACE; 15 s in
FINALIZING; all on an elapsed-realtime clock.

## 4. Listener lifecycle (new in v2)

| Event | Pairing listener | Main listener |
|---|---|---|
| App start | closed | open (mTLS, pinned peers only) |
| Offer SHOWING | opened on an ephemeral port | unchanged |
| Offer LOCKED | stays open only for the locked session; new connections get `busy` on the application layer or are refused at TLS level (OQ-14) | unchanged |
| Terminal state (paired, ended, expired) | closed; open connections closed | unchanged |
| App quit or crash | gone | gone |

Invariants I1 to I7 of [ARCHITECTURE.md](ARCHITECTURE.md) section 5.2 apply to every row.

## 5. Write points (unchanged in substance from v1 section 6.4)

| Side | Mode | When | What |
|---|---|---|---|
| Phone | `new` | after M5 is verified | `replacePin(mid, expected, IK_M, name)` -> `created` or `refreshed`; then M6 |
| Phone | `repair`, same key | after M5 | `replacePin` -> `refreshed`; then M6 |
| Phone | `repair`, different key | after M5 and the user's "Replace" | `replacePin` -> `replaced`; reset per-device state; then M6 |
| Mac | both | after M6 is verified | `replacePin(deviceId, expected, IK_P, name, verifiedPlatform)`; reset on `replaced`; end other sessions of that device |

Compare-and-set: a write happens only if the stored state still equals what was observed earlier
(`absent`, or the key). Mac: in-memory state rolled back when the Keychain write fails (VERIFIED).
Android: under `trustLock`, `commit()` result checked (VERIFIED).

## 6. Interruptions and recovery

| Event | Mac | Phone | Result |
|---|---|---|---|
| Phone loses Wi-Fi before M1 | offer SHOWING until expiry | RESOLVING or CONNECTING fails | scan again; the offer is still valid until it expires |
| Phone loses Wi-Fi after the lock | AWAIT_PHONE_AUTH or later times out (15 s), offer ENDED | FAILED | a new code is needed (single use) |
| Mac sleeps or locks | offer and locked session invalidated, `reject failed` sent if possible | sees close or reject | new code |
| Mac app quits or crashes | offer gone | closed socket, FAILED | new code |
| Phone app killed | closed socket, ENDED | gone | new code |
| M6 lost | Mac never writes | phone has a pin (after M5) | pair again in mode `new`: phone sees `refreshed`, Mac sees `created` (same key) |
| Mac write fails | ENDED(`saveFailed`) | the first mTLS attempt fails, FAILED | pair again |
| Phone pin write fails | n/a | "Couldn't save the pairing", closes before M6 | Mac times out; nothing written on either side |
| Identity changes on the Mac while the QR is shown | offer ENDED(`identityChanged`) | n/a | new code |
| Forget of the repair target on the Mac while its offer is live | offer ended | | start again |
| Two scans at once on the phone | n/a | a new scan cancels the previous handshake | one handshake |

There is no automatic resume of a half-finished pairing. A pairing is cheap to repeat and the QR is
single use, so recovery is always "make a new code".

## 7. Why the pairing path cannot bypass authorization

| Risk | Control |
|---|---|
| A client uses the pairing endpoint to reach application features | the pairing session accepts only `qrpair.*` kinds; other kinds close it; the routing layer sees no identified peer for it (I3, I6) |
| An unknown client key is accepted by the main endpoint | the main listener's verify callback accepts only registry SPKIs; the pairing listener's configuration is a separate object (I2) |
| The ALPN selects the wrong behaviour | listeners also refuse the other ALPN; the callback is not the only guard (A section 5.2, option (b)) |
| A pin is created from a connection that never authenticated | pins only through compare-and-set after M6 or M5, in both modes (I5) |
| A pairing connection continues as a normal session | the pairing connection is closed at the end; the phone reconnects through the main listener (I4) |
| The pairing listener is reachable for long | it exists only while the offer lives (I1) |
| Two sessions in mode `qr` | at most one (I7) |
| A mode confusion between `new` and `repair` | the mode is local, not on the wire; `new` never replaces a pin (v1 R3); `repair` accepts only its target (v1 R4) |
| Hints, such as a `paired` flag, creating a target | none exist in `qrpair.*`; the strict decoder rejects them (v1 R2, VERIFIED decoder) |

## 8. What the UI must not do

- Show `ps`, the URI text, `pid` or the check code in logs or diagnostics.
- Offer "Pair again" or "Forget" from a hint sent by the peer (v1 R2).
- Offer any pairing path that does not need the camera (v1 decision D5).
- Describe the pairing as making later communication secure beyond what TLS gives.
