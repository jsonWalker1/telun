# Unknown key-share (UKS) and identity misbinding

> Card = navigation aid, not an authority. Written 2026-10-31.

## 1. Summary
A UKS attack makes a victim believe it shares a key with party C while it actually shares it
with B. "This arises when the identity associated with a key is not properly bound to the key."

## 2. Mechanism / property
- Definition and fingerprint variant (an attacker advertises another endpoint's certificate
  fingerprint as its own). Verified: [RFC8844 §2, standards/rfc8844.txt:133–177; §4, 446–469].
- TLS 1.3 "Peer Authentication" property: each side's view of the peer identity matches.
  Verified: [RFC9846 App. F.1, rfc9846.txt:6453–6644].
- TLS 1.3 with raw public keys or self-signed certificates "may be vulnerable to misbinding
  attacks"; mitigation via `external_id_hash` (RFC 8844). Verified: [RFC9846 App. F.9, rfc9846.txt:6984–6993].
- In signature modes the client signature covers the transcript and "provides a MAC tied to both
  identities" ([SIGMA] cited). Verified: [RFC9846 App. F.1, rfc9846.txt:6453–6644].
- X3DH: identity binding must be added by the application. Heading verified: [X3DH §4.8, protocols/signal-x3dh.txt:211–218].

## 3. Preconditions
A party's signature/MAC does not cover the identity of the intended peer, or identities are
compared in a non-canonical way.

## 4. Impact
Mutual authentication fails without key compromise; messages are attributed to the wrong peer.

## 5. Sources
RFC 8844 §2, §3, §4 · RFC 9846 App. F.1, F.9 · X3DH §4.8. Not local: SIGMA paper (`krawczyk-sigma-2003`), Blake-Wilson & Menezes 1999.

## 6. Where to check in Bridgey
- Bridgey pins **raw** P-256 identity keys (no certificates) — the RFC 9846 App. F.9 setting.
- For each signature and MAC in the QR handshake: does it cover the *peer's* identity (key and
  deviceId) and the pairing context (pairing id, Mac fingerprint, session id)?
- Are identities compared canonically everywhere (exact string vs UUID value; key encoding)?
  Mixed comparison rules can create two records for one identity.

## 7. Open questions
- Where is the canonical form of a deviceId defined for pins created by QR pairing?
