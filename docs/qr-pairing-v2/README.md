# QR Pairing v2: research and design documentation

Status: **research and proposal, nothing implemented, nothing approved.** Date: 2026-12-05.
Branch at the time of writing: `feature/multi-mac-attention` (the working tree has other uncommitted
changes that this work did not touch). This folder contains Markdown only.

QR Pairing v2 is the first-contact step of the planned move to TLS 1.3 with mutual TLS (mTLS), P-256
device identities and the Trust Registry. At first contact the devices know nothing about each other,
so the Trust Registry cannot authorize anything yet. The QR code on the Mac screen is the only
out-of-band channel, and v2 has to turn it into trust.

**A human cryptographer must review `PROTOCOL.md` before any implementation is used by anyone other
than its developer.** Nothing here replaces that review.

## Evidence labels

| Label | Meaning |
|---|---|
| VERIFIED | read in the code in this repository during this research (file and line given) |
| DOCUMENTED | stated in a document, not checked against code |
| INFERRED | derived from verified facts, not directly observed |
| PROPOSED | new design, not decided |
| UNKNOWN | not verified; needs a spike or a source |

Nothing was built, run or tested for this research. "VERIFIED" therefore means "read in the source",
never "observed running".

## Files

| File | Content |
|---|---|
| [CURRENT_STATE_V1.md](CURRENT_STATE_V1.md) | what QR Pairing v1 really does, checked against code, with file references and the differences from its documentation |
| [ARCHITECTURE.md](ARCHITECTURE.md) | the v2 design: QR content, fingerprint definition, key storage, how pairing fits TLS, first-contact authentication options, separate listener vs ALPN |
| [PROTOCOL.md](PROTOCOL.md) | the proposed v2 messages, key schedule, replay protection and the alternative sketch |
| [THREAT_MODEL.md](THREAT_MODEL.md) | 20 scenarios with path, impact, defence and residual risk |
| [STATE_MACHINE.md](STATE_MACHINE.md) | states, transitions, timers, interruption and recovery on both devices |
| [TEST_PLAN.md](TEST_PLAN.md) | test cases by category, written before implementation |
| [SPIKE_PLAN.md](SPIKE_PLAN.md) | a small isolated experiment plan with PASS/FAIL criteria (not run) |
| [OPEN_QUESTIONS.md](OPEN_QUESTIONS.md) | unresolved questions, contradictions found, and decisions that need the owner |

## Summary of the main findings

1. **V1 is not "`ps` plus `mfp`".** The code implements a full signed-and-MACed ephemeral ECDH
   handshake keyed by `ps` (a TLS 1.3 style key schedule, SIGMA-I shape) on the existing TCP
   transport. `ps` is never sent; it only keys a binder and MACs (`QrPairingV1.swift`,
   `QrPairingResponder.swift`). The QR carries four values: `pid`, `ps`, `mid`, `mfp`.
2. **`mfp` today is `SHA-256` of the 65-byte X9.63 point, not of a DER SubjectPublicKeyInfo**
   (`QrPairingResponder.swift:209`). V2 needs one fingerprint definition that the TLS layer can compute
   from a certificate. SHA-256 over a strictly validated 91-byte SPKI DER is workable (see
   ARCHITECTURE section 3); it is the same information as today, in a different encoding.
3. **Sending `ps` inside TLS is not needed and not recommended.** Proving knowledge of `ps` with a MAC
   bound to both TLS keys achieves the goal without ever revealing `ps` to the other side.
4. **The recommended first step (R1)** keeps the v1 handshake messages and their reviewed key schedule,
   carries them inside TLS 1.3 on a separate pairing listener, adds the TLS key fingerprints to the
   transcript, and removes the hand-over of a v1 session key. This changes the least cryptography.
   A simpler alternative (R2) is sketched and needs its own review.
5. **The Mac cannot use its current identity key in TLS as it is.** It is a CryptoKit
   `SecureEnclave.P256.Signing.PrivateKey` held as an opaque blob (`IdentityKey.swift:60`), not a
   `SecKey`. A TLS identity needs a `SecIdentity` (UNKNOWN whether the blob can be wrapped). The most
   likely consequence is a new Mac key, a new pin on every phone, and therefore a re-pairing.
6. **Pairing must not bypass normal authorization.** The proposal uses a pairing-only listener that
   exists only while a QR offer is live, its own ALPN, and a session mode that accepts nothing but
   the pairing messages.

## Decisions that need a human

Listed in full in [OPEN_QUESTIONS.md](OPEN_QUESTIONS.md), section 3. The most important:
variant A (identity key is the TLS key, re-pairing needed) versus variant B (separate TLS key signed
by the identity); R1 versus R2; the fingerprint encoding; separate port versus ALPN only; what the
migration of existing pairs looks like (the v1 rules would reset device settings on a replacement).

## Not covered

BLE (the owner deferred it until after TLS), UDP, cloud relay, new Mac to Mac pairing (v1 decision A
stays), non-camera pairing (v1 decision D5 stays), and the record layer for non-TLS channels.
