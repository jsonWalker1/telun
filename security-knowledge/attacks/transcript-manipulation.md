# Transcript manipulation and incomplete transcript coverage

> Card = navigation aid, not an authority. Written 2026-10-31.

## 1. Summary
If the bytes that are hashed, signed or MACed do not uniquely and completely represent what was
exchanged, an attacker can change unauthenticated fields, splice sessions, or make two parties
agree on keys while disagreeing on context.

## 2. Mechanism / property
- TLS transcript hash = Hash of the concatenation of each handshake message **including its
  type and length header**; HelloRetryRequest special case. Verified: [RFC9846 §4.1, rfc9846.txt:1063–1108].
- PSK binder is an HMAC over the transcript hash of a **partial** ClientHello "up to and including
  the PreSharedKeyExtension.identities field" — everything except the binders list itself; the
  full ClientHello is used in all other transcript hashes; computed like Finished with
  BaseKey = binder_key. Verified: [RFC9846 §4.3.11.2, rfc9846.txt:2586–2632] (RFC 8446 §4.2.11.2, rfc8446.txt:3225–3276).
- CertificateVerify covers `Transcript-Hash(Handshake Context, Certificate)`; Finished covers
  `Transcript-Hash(Handshake Context, Certificate*, CertificateVerify*)`.
  Verified: [RFC9846 §4.5.2, rfc9846.txt:3010–3108; §4.5.3, 3109–3169].
- Handshake traffic secrets derive from `ClientHello...ServerHello`. Verified: [RFC9846 §7.1, rfc9846.txt:4034–4189].
- HKDF-Expand used as a collision-resistant function needs ≥ 256-bit outputs. Verified: [RFC9846 App. F.1.1, rfc9846.txt:6645–6670].

## 3. Preconditions
Ambiguous encoding (no lengths/tags, non-canonical serialisation), fields that travel on the
wire but are not in the transcript, a MAC that covers itself or an undefined truncation, or
parsing that differs between the JSON layer and the hashed layer.

## 4. Impact
Splicing, identity misbinding, downgrade, silent interop failures that tempt implementers to relax checks.

## 5. Sources
RFC 9846 §4.1, §4.3.11.2, §4.5.2, §4.5.3, §7.1, App. F.1.1. Not local: SLOTH (transcript collisions) — no local source.

## 6. Where to check in Bridgey
- QR transcript encoding (§4.2): is it injective (fixed tags, explicit lengths, fixed order)?
  For every JSON field of every message: is it in the transcript, or is it the MAC itself?
  Which context fields (label, version, pairing id, Mac id, fingerprint, session id) are bound?
- First-message MAC (binder): over exactly which bytes? Is the truncation defined so the MAC
  never covers itself? Is the full message then used in later transcript hashes?
- Is each signature and each Finished/Done MAC over the transcript *up to and including* the
  right items, in the right order?
- JSON vs transcript: canonical base64, exact sizes, unknown keys rejected?

## 7. Open questions
- Shared test vectors for every intermediate transcript hash (QR §11.1)?
