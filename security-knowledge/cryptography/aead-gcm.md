# AEAD and AES-GCM

> Card = navigation aid, not an authority. Written 2026-10-31.

## 1. Summary
AES-GCM is an AEAD: confidentiality plus integrity of plaintext and associated data. Its
security collapses if a (key, IV) pair is ever used for two different inputs.

## 2. Property / mechanism
- Uniqueness requirement: probability of the same IV and key on two distinct inputs ≤ 2^-32;
  "almost as important as the secrecy of the key". Verified: [SP 800-38D §8, _cache/nist/nistspecialpublication800-38d.txt:1128–1147].
- Two IV constructions, exactly one per key: deterministic (fixed field + invocation counter;
  for a fresh key limited to one session the fixed field may be arbitrary but the protocol must
  keep invocation fields distinct) or RBG-based (≥ 96 random bits). Verified: [SP 800-38D §8.2–§8.2.2, text 1174–1253].
- RBG-based IVs (or non-96-bit deterministic IVs): at most 2^32 invocations per key. Verified: [SP 800-38D §8.3, text 1254–1289].
- Tag length t ∈ {128,120,112,104,96} (64/32 only under App. C); one fixed t per key. Verified: [SP 800-38D §5.2.1.2, text 675–695].
- Nonce reuse: attacker gets XOR of plaintexts and recovers the hash key → forgeries "trivial".
  Verified: [RFC5116 §5.1.1, standards/rfc5116.txt:768–798].
- TLS 1.3 nonce: 64-bit sequence number XOR static per-sender IV; first record under a key uses
  sequence 0; separate sequence per direction. Verified: [RFC9846 §5.3, rfc9846.txt:3651–3683].
- Replay is not prevented by GCM itself; see [SP 800-38D App. D, text 1615–1635] (heading verified).

## 3. Assumptions
Fresh key per session (SP 800-38D §8.1, text 1148–1173, heading verified); one IV construction
per key; fixed tag length; decrypt-failure handling does not leak partial plaintext.

## 4. Impact when violated
Two records under one (key, IV): loss of confidentiality of both and loss of integrity for the
key's lifetime (RFC 5116 §5.1.1).

## 5. Sources
SP 800-38D §5.2.1.2, §8, §8.1–§8.3, App. A, App. D · RFC 5116 §3.1, §5.1.1 · RFC 9846 §5.3, §7.3.
Not local: Joux 2006 (`joux-gcm-2006`), Böck et al. 2016 (`boeck-nonce-disrespecting-2016`).

## 6. Where to check in Bridgey
- QR handshake records: how many records are sealed under each (key, IV)? Are keys and IVs
  distinct per direction? Can a record ever be rebuilt and sealed again (ECDSA signatures are
  randomized, so a rebuilt plaintext differs)? Is the tag length fixed?
- v1 record layer (QR §5.6, `ProtocolCrypto.swift`, `PairingCoordinator.kt`): which IV
  construction (SP 800-38D §8.2.1 or §8.2.2)? One key for both directions? Invocation limit (§8.3)?
- Input/video channels (`ChannelSecurity.swift`): key per direction and per channel instance?

## 7. Open questions
- Record layer v2 (QR §14): per-direction keys and counter nonces as in RFC 9846 §5.3?
