# ECDSA (P-256) signatures and signature domain separation

> Card = navigation aid, not an authority. Written 2026-10-31.

## 1. Summary
ECDSA proves possession of a private key over a message. In protocols, *what* is signed
(context string, padding, transcript) decides whether a signature can be reused elsewhere.

## 2. Property / mechanism
- Verification: reject unless 1 ≤ r, s ≤ n−1; H = Hash(M); reject if R1 is the point at
  infinity; accept iff r = x(R1) mod n. Public key validity "should also be checked". Verified:
  [FIPS 186-5 §6.4.2, _cache/nist/NIST.FIPS.186-5.txt:1182–1207].
- Generation: a fresh per-message secret k for every signature; k and k^-1 must be protected.
  Verified: [FIPS 186-5 §6.4.1, text 1142–1181].
- TLS 1.3 CertificateVerify signs `0x20 × 64 || context string || 0x00 || Transcript-Hash(...)`;
  the 64-byte pad exists because an older TLS format let attackers obtain a signature over a
  chosen 32-byte prefix; context strings ("TLS 1.3, server/client CertificateVerify") separate
  signatures "made in different contexts, helping against potential cross-protocol attacks".
  Verified: [RFC9846 §4.5.2, rfc9846.txt:3010–3108] (RFC 8446 §4.4.3, rfc8446.txt:3823–3944).
- Key usage: "a single key shall be used for only one purpose" (lists digital signatures as one
  purpose). Verified: [SP 800-57 Pt1 r5 §5.2, _cache/nist/NIST.SP.800-57pt1r5.txt:1880–1919].
  Note: reusing one signing key in several *signature* protocols is still "one purpose" in the
  SP 800-57 sense; the cross-protocol risk comes from message formats, not from this rule.
- Noise: a static key "should not be used outside of Noise ... would require extremely careful
  analysis". Verified: [Noise rev34 §14, protocols/noise.md:1826–1921].

## 3. Assumptions
Every message ever signed with a given key starts with a fixed, protocol-unique prefix, so
no two protocols' signed byte strings can be equal (prefix-free formats).

## 4. Impact when violated
A signing oracle in protocol A yields a valid signature for protocol B (cross-protocol attack).
Reused or biased k reveals the private key (FIPS 186-5 §6.4.1 requires a fresh k; attacks not stored).

## 5. Sources
FIPS 186-5 §6.4.1, §6.4.2 · RFC 9846 §4.5.2 · SP 800-57 Pt1 r5 §5.2 · Noise §14.
Not local: CVE-2022-21449 (Java ECDSA r = s = 0) — no local source.

## 6. Where to check in Bridgey
- Every place an identity key signs (QR spec §5.4; legacy reconnect; BLE auth; any debug/POC
  path): list the exact signed byte string of each. Are they prefix-free relative to each other?
  Does any start with peer-controlled bytes? Compare with the RFC 9846 §4.5.2 layout (pad +
  context + 0x00 + hash).
- Signature encoding: strict DER? r, s range checked (FIPS 186-5 §6.4.2 step 1)? Is the signed
  input the message (hashed once inside ECDSA) or a pre-computed digest — the same on CryptoKit and JCA?
- Is the verifying public key validated (FIPS 186-5 §6.4.2 "should also be checked")?

## 7. Open questions
- Should the cross-protocol signing table live in `docs/protocol.md`?
