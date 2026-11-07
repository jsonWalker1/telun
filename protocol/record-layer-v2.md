# Record Layer v2 — profile specification (draft, not on the wire)

**Status:** IMPLEMENTED as a pure crypto module on both platforms (`RecordLayerV2.swift`,
`RecordLayerV2.kt`) with shared vectors (`test-vectors/record-v2.properties`). **Not wired to any
transport.** Nothing on the wire changes until the reconnect handshake v2 that produces the traffic
secret exists and the whole profile has passed human cryptographic review (Security v2 doc, P0).

Source of the design: Security v2 doc §5 and its review notes (2026-10-25), `docs/record-layer-v2-analysis.md` §7.
The construction is copied from TLS 1.3 (RFC 8446): `HKDF-Expand-Label` (§7.1), per-sender write key
and IV (§7.3), per-record nonce = IV XOR sequence (§5.3), record header as additional data (§5.2).
No new primitive: HMAC-SHA256, HKDF-Expand, AES-256-GCM from CryptoKit / JCA.

## Inputs

| Input | Size | Origin |
|---|---|---|
| `T` traffic secret | 32 B | output of an authenticated handshake (not defined here — blocker, see below) |
| handshake role | initiator / responder | the role this device had in the handshake that produced `T` |
| channel | `ctl`=1, `input`=2, `video`=3, `ble`=4 | which transport the records protect |
| instance | 1–32 B | unique per `(T, channel)`; see "Channel instance" |

## Key schedule

```
HKDF-Expand-Label(S, L, C, n) = HKDF-Expand(S, u16(n) ‖ u8(len("bridgey2 " ‖ L)) ‖ "bridgey2 " ‖ L ‖ u8(len(C)) ‖ C, n)

sid               = HKDF-Expand-Label(T, "sid", "", 16)
dir_secret(c,i,d) = HKDF-Expand-Label(T, c ‖ " " ‖ d, i, 32)      c ∈ {ctl,input,video,ble}, d ∈ {i2r,r2i}
key               = HKDF-Expand-Label(dir_secret, "key", "", 32)
iv                = HKDF-Expand-Label(dir_secret, "iv",  "", 12)
```

- `i2r` = records sent by the handshake **initiator**, `r2i` = sent by the responder. Directions are
  protocol roles, never platforms (Mac ↔ Mac pairs exist).
- `"bridgey2 "` replaces TLS's `"tls13 "` prefix, so no Bridgey key can equal a TLS key. The
  implementation is checked against the RFC 8448 trace with the `"tls13 "` prefix.
- The `sid` in the AAD is derived from `T`, not chosen by the initiator (review note).

## Channel instance (nonce reuse on reopen)

An input or video channel can be stopped and reopened inside one session. If its key came from `T` and
the channel name alone, the sequence would restart at 0 and repeat `(key, nonce)` — catastrophic for
AES-GCM. Therefore:

1. The instance is the HKDF-Expand-Label **context** of `dir_secret`: a new instance gives a new key,
   a new IV and a fresh nonce space.
2. A `RecordKeySchedule` refuses to derive the same `(channel, instance)` twice (`instanceReused`).
   That is the local guarantee: one schedule = one `T`, so no `(key, nonce)` pair can repeat.
3. Instance encodings:
   - `ctl`: `instance = 0x00` (one control channel per session).
   - `input` / `video`: `opener(1 B: 0 = initiator, 1 = responder) ‖ u64 counter`, the counter strictly
     increasing per opener. The opener byte keeps both peers' counters disjoint.
   - `ble`: the 16 bytes of the `linkId`, since each BLE link has its own handshake and its own `T`.

## Record

```
header = u8 version (2) ‖ u8 channel ‖ u8 direction (0 = i2r, 1 = r2i) ‖ u32 length   (7 bytes, big endian)
length = len(ciphertext ‖ tag)
nonce  = iv XOR (0x00000000 ‖ u64 seq)
aad    = header ‖ sid
record = header ‖ AES-256-GCM(key, nonce, plaintext, aad)   (16-byte tag appended)
```

- The sequence is **not transmitted**. It starts at 0 per direction and channel instance, increments
  by one per record and is never reused. Both sides count, as in TLS over an ordered transport.
- All application fields (`kind`, `messageId`, file metadata …) live inside the plaintext.

## Receiver rules (fail closed)

The receiver checks, in order: total size ≥ 7 + 16; `version == 2`; `channel` = its own; `direction` =
the peer's sending direction; `length` = remaining bytes and ≤ `maxPlaintext + 16`; then AES-GCM open
with the expected sequence. **Any** failure closes the opener permanently; every later call fails with
`closed`. No error detail is sent to the peer. Replay, reorder, drop and reflection all fail
authentication because the expected nonce or the key does not match.

## Limits

- `recordLimit = 2^24` records per direction and instance, then `limitReached` and the session closes
  (no rekey). Review note proposal; the exact AES-GCM figure (RFC 8446 §5.5) is for the human reviewer.
- `maxPlaintext` default 65,000 bytes (fits the 65,536-byte TCP line limit after framing). BLE uses
  its own smaller limit.

## Requirements on the future wiring (security-reviewer 2026-11-07, APPROVE WITH CONDITIONS)

The module guarantees uniqueness only inside one `RecordKeySchedule`. Before any transport uses it:

- **R1 — exactly one schedule per `T`.** A second schedule from the same `T` derives the same keys and
  starts at sequence 0 (nonce reuse). The handshake object must create the schedule once and drop `T`;
  `T` is fresh per session (both sides contribute ephemerals) and never stored.
- **R2 — the role comes from the authenticated transcript**, never from "who dialled". If both sides
  believed they were the initiator they would both seal with the `i2r` key from sequence 0. Bind the
  role into the derivation of `T` and confirm it in the transcript before the first record.
- **R6 — no silent v1 fallback after a v2 failure an attacker can cause.** If both sides claim v2
  inside a v1 session, that session must abort (TLS downgrade-sentinel idea), not just record the claim.
- **R7 — a peer-proposed channel instance must carry the peer's opener byte**, else reject it.
- An opener failure closes the whole session, sealer included (the module closes only the opener).

Known deviations: the receiver enforces the record limit (TLS says receivers SHOULD NOT; here it only
closes earlier). The Kotlin sealer/opener constructors are `internal`, not private to the schedule
(R3): only `RecordKeySchedule.open` may create them. Secrets are not zeroed (R8).

## Not decided here — blockers for human cryptographic review

1. The handshake that produces `T` (reconnect v2, QR pairing): key schedule, transcript, roles.
2. Whether the instance mechanism (counter vs. fresh nonces from both sides) is preferred.
3. The record limit figure.
4. Whether to adopt Noise or real TLS instead of this profile (Security v2 §6, option C).
