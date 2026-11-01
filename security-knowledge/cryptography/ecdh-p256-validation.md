# ECDH on P-256 and public-key validation

> Card = navigation aid, not an authority. Written 2026-10-31.

## 1. Summary
Before using a peer's P-256 public key in ECDH, check that it is a valid point. The shared
secret Z is the x-coordinate of the resulting point, as a fixed-length octet string.

## 2. Property / mechanism
- TLS 1.3: for secp256r1/384r1/521r1 "peers MUST validate each other's public value Q":
  (1) Q ≠ point at infinity, (2) x, y in the correct interval, (3) (x, y) satisfies the curve
  equation; subgroup membership check not needed for these curves.
  Verified: [RFC9846 §4.3.8.2, rfc9846.txt:2256–2295] (RFC 8446 §4.2.8.2, rfc8446.txt:2807–2846).
- Z = x-coordinate as an octet string from the field-element-to-byte-string conversion; it has
  constant length and "leading zeros ... MUST NOT be truncated". Verified: [RFC9846 §7.4.2, rfc9846.txt:4264–4298].
- NIST full validation (identity check, coordinate range, on-curve, nQ = O) "shall be used when
  assurance of full public-key validity is required (or desired) for a static or ephemeral" key.
  Verified: [SP 800-56A r3 §5.6.2.3.3, _cache/nist/NIST.SP.800-56Ar3.txt:2477–2513].
- Partial validation (no subgroup check) "shall only be used when ... acceptable for an
  **ephemeral** ECC public key". Verified: [SP 800-56A r3 §5.6.2.3.4, text 2514–2556].
- ECC CDH primitive: compute P = h·dA·QB; if P = O, destroy intermediates and output an error;
  else Z = x_P; destroy intermediates. Verified: [SP 800-56A r3 §5.7.1.2, text 2694–2724].
- The "all-zero shared secret" abort in RFC 9846 §7.4.2 is specified for **X25519/X448**
  (with RFC 7748 §6), not for the NIST curves. Verified: [RFC9846 §7.4.2, rfc9846.txt:4264–4298].

## 3. Assumptions
P-256 has cofactor 1 (stated in RFC 9846 §4.3.8.2 as "do not need to verify membership in the
correct subgroup"); the platform ECDH implementation follows SP 800-56A.

## 4. Impact when violated
Invalid-curve / small-subgroup inputs can leak bits of a reused private key (classic
invalid-curve attacks; no local source — papers not stored). With strictly ephemeral keys the
practical impact is smaller, but validation is still a MUST in RFC 9846.

## 5. Sources
RFC 9846 §4.3.8.2, §7.4.2 · SP 800-56A r3 §5.6.2.3.3, §5.6.2.3.4, §5.7.1.2 · RFC 7748 §6 (X25519 only).

## 6. Where to check in Bridgey
- QR spec §5.2 / §6.3 and both implementations: is every peer public key (ephemeral **and**
  identity) validated before use, with which routine (full vs partial — partial is for ephemeral
  keys only)? At which step of the validation order?
- Which failure check is applied to the shared secret: "P = O" (SP 800-56A §5.7.1.2) or
  "all-zero Z" (RFC 9846 §7.4.2, X25519/X448 only)?
- Is Z kept at 32 bytes with leading zeros on both platforms?
- Android `decodePublicKey` and CryptoKit `P256.KeyAgreement.PublicKey(x963Representation:)`:
  what do they actually check? (CryptoKit docs: no local source — needs a negative test.)
- Legacy reconnect ECDH path — same questions.

## 7. Open questions
- A shared negative test vector set (off-curve point, x or y ≥ p, infinity encoding) for Swift and Kotlin?
