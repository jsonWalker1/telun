# Nonce and per-message-secret reuse

> Card = navigation aid, not an authority. Written 2026-10-31.

## 1. Summary
Several primitives require a value that must never repeat under the same key: the AEAD
nonce/IV, the ECDSA per-message secret k, and ephemeral DH keys.

## 2. Mechanism / property
- AES-GCM: same key and IV on two distinct inputs → XOR of plaintexts and recovery of the hash
  key, forgeries. Verified: [RFC5116 §5.1.1, rfc5116.txt:768–798]; requirement and constructions:
  [SP 800-38D §8–§8.3, text 1128–1289]; see `cryptography/aead-gcm.md`.
- TLS 1.3 avoids reuse by per-direction keys/IVs and a per-direction sequence number that starts
  at 0 for each key and must not wrap (rekey or close). Verified: [RFC9846 §5.3, rfc9846.txt:3651–3683; §7.3, 4211–4250].
- ECDSA: a fresh k at every signature generation. Verified: [FIPS 186-5 §6.4.1, text 1142–1181].
- Noise: ephemeral keys "must never be reused"; nonces must not wrap. Verified: [Noise rev34 §14, protocols/noise.md:1826–1921].
- X3DH: replayed initial message → same SK unless the responder randomises. Verified: [X3DH §4.3, protocols/signal-x3dh.txt:176–181].

## 3. Preconditions
One key used by both directions with independent nonce sources; random nonces beyond their
limit; retries that re-encrypt; state lost on restart; deterministic RNG state cloned.

## 4. Impact
Loss of confidentiality and integrity (GCM); private-key recovery (ECDSA k reuse); key reuse
across sessions (ephemeral reuse).

## 5. Sources
RFC 5116 §5.1.1 · SP 800-38D §8 · RFC 9846 §5.3, §7.3 · FIPS 186-5 §6.4.1 · Noise §14 · X3DH §4.3.
Not local: Joux 2006; Böck et al. 2016.

## 6. Where to check in Bridgey
- For every AEAD key (QR handshake records, v1 session key, input/video channel keys): who
  encrypts under it, in which direction, with which nonce source, and what bounds the count?
- Are two different messages ever sealed under the same key and IV (e.g. both directions sharing
  one key/IV, or a retry)?
- Are ephemeral keys and handshake nonces generated per attempt and erased afterwards?
- Is the RNG result checked on both platforms (`SecRandomCopyBytes`, `SecureRandom`)?

## 7. Open questions
- A channel re-opened under the same key: does the nonce sequence restart? (Security v2 notes
  mention this class for channel keys — not re-verified here.)
