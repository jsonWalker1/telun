# Replay attacks

> Card = navigation aid, not an authority. Written 2026-10-31.

## 1. Summary
An attacker re-sends a captured valid message (or a whole first flight) so that the receiver
acts on it again, or derives the same keys again.

## 2. Mechanism / property
- TLS 1.3 0-RTT data is replayable; binders do **not** prevent replay; servers need single-use
  tickets or ClientHello recording. Verified: [RFC9846 §8, rfc9846.txt:4334–4386; §8.1, 4387–4410].
- Server data sent before the client's Finished has no assurance of liveness ("the ClientHello
  might have been replayed"). Verified: [RFC9846 §4.5.3, rfc9846.txt:3109–3169].
- GCM gives no replay protection by itself. Heading verified: [SP 800-38D App. D, text 1615–1635].
- X3DH: an initial message without a one-time prekey "may be replayed"; a replayed message
  makes the receiver derive the same SK, so post-X3DH protocols MUST randomize the key with fresh
  input. Verified: [Signal X3DH §4.2–§4.3, protocols/signal-x3dh.txt:170–181].

## 3. Preconditions
Attacker can capture and inject; the receiver keeps no state (counter, nonce cache, lock) that
makes the second copy distinguishable, or derived keys do not depend on fresh receiver input.

## 4. Impact
Duplicate actions; key reuse (if keys do not include fresh receiver randomness); resource
exhaustion (burning single-use offers).

## 5. Sources
RFC 9846 §8, §8.1, §4.5.3 · SP 800-38D App. D · X3DH §4.2, §4.3.

## 6. Where to check in Bridgey
- QR pairing: what makes a second copy of each message (M1…M6) distinguishable — offer lock,
  fresh ephemeral keys and nonces in the transcript, per-socket session ids? Can a replayed first
  message consume a single-use offer (availability) even if it cannot complete?
- Do all derived keys depend on fresh input from the **receiver** (X3DH §4.3)?
- v1 record layer: is the message id inside the AEAD? How large is the replay window/cache?
- BLE frames and any message kind allowed outside the TCP session.

## 7. Open questions
- Does the threat-model table distinguish authentication from availability for replay?
