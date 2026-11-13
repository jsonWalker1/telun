# BLE P3 proposal: admission ticket (SV2-F8 residual, helps SV2-F7)

Status: **PROPOSAL — not implemented.** Changes the BLE handshake, so it needs human cryptographic
review before any code (see CLAUDE.md, docs/SECURITY_STATUS.md). Not for local-AI implementation.
Date: 2026-11-13. Context: the SV2-F8 fix (evict the oldest unauthenticated connection ≥ 3 s old)
only stops a *passive* slot holder. The security review (2026-11-13) confirmed the residual below.

## Problem

Admission on the phone is keyed by the Bluetooth address, which the attacker chooses. An active
central that disconnects and reconnects each of the 4 slots faster than `minEvictAgeMs`, rotating
addresses, keeps every slot too young to evict, so the trusted Mac is refused (`connection_limit`).
The first handshake frame does not help: `ble.offer {v, linkId, deviceId, publicKey}` carries only
values a sniffer can copy (`deviceId` travels in clear) or anyone can generate (ephemeral key).

Goal: the phone can tell, from the **first frame and before any slot competition matters**, that a
connection very likely belongs to a paired Mac — using something an attacker without the pairing
cannot produce — and give such connections a slot strangers cannot take.

Non-goals: stopping raw link-layer connections that never touch the Bridgey service (controller
capacity, review finding F8-R2; needs a hardware measurement, not protocol work); TCP.

## Design sketch

1. **Admission key per paired Mac.** After every authenticated TCP session (or at QR pairing), the
   phone sends the Mac, inside the existing encrypted session, a random 32-byte `bleAdmissionKey`
   and stores it next to that Mac's pin. No new primitive: an HMAC key distributed over a channel
   that is already authenticated and encrypted. Rotated on each delivery; the phone keeps the
   previous key for a grace period so a Mac that missed the rotation still gets in.
2. **Ticket in the first frame.** New first frame `ble.hello {v: 2, linkId, nonce, ticket}` with
   `ticket = HMAC-SHA256(bleAdmissionKey, "bridgey-ble-admit-v1" \0 linkId \0 nonce)[0..16]`.
   No `deviceId` in clear: the phone tries the keys of its paired Macs (a handful). This also
   removes the clear `deviceId` that SV2-F7 is partly about.
3. **Two-tier admission on the phone** (`BleAdmission`):
   - A new connection gets a provisional slot as today.
   - A provisional connection that has not sent a valid ticket within ~500 ms is evictable at once
     (no 3 s protection); a valid ticket upgrades it to `TICKETED`.
   - `TICKETED` connections are never evicted by provisional ones, and one slot is reserved for them:
     a provisional newcomer may never take the last free slot.
   - The full handshake (offer/answer/confirm, or its SIGMA-I successor) still runs; the ticket only
     decides admission priority, never trust.
4. **Replay.** A sniffed ticket is bound to its `linkId`. The phone remembers `linkId`s it accepted
   for a time window and refuses a reuse. A relayed or replayed ticket gives the attacker at most one
   protected slot until the handshake fails; the reserved slot then frees after the auth timeout.

## Open questions for the cryptographic review

1. Is an HMAC ticket under a key delivered over the TCP session acceptable, or should admission be
   folded into the SIGMA-I handshake v2 (the phone sends nothing identifying before the Mac proves)?
2. Truncation to 128 bits, key rotation and grace window, and the replay window size.
3. Interaction with handshake v2 (H2-1..H2-5 in the v2 design) and with SV2-F7 privacy: can the
   ticket be linked across connections by a passive observer? (`nonce` + fresh `linkId` per attempt.)
4. What happens when the phone is reset or a pin is replaced: the old key must die with the pin.
5. Version policy: `ble.hello v2` vs v1 offer — downgrade handling via `SecurityVersionPolicy`.

## Tests to plan (later)

- Pure `BleAdmission`: provisional vs ticketed tiers, reserved slot, 500 ms provisional eviction,
  the residual attacker-cycling scenario (today's `residual…` test must flip to "Mac admitted").
- Shared vectors for the ticket (Mac Swift + Android Kotlin + Python reference), like QR Pairing v1.
- Hardware: flooding central + trusted Mac; measure admission-to-auth time.
