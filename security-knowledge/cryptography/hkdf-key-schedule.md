# HKDF and the TLS 1.3-style key schedule

> Card = navigation aid, not an authority. Written 2026-10-31. "Verified" means the
> cited lines were read in the stored file on that date. Cite the primary text, not this card.

## 1. Summary
HKDF is Extract-then-Expand. TLS 1.3 chains secrets with HKDF-Extract (salt = current
secret, IKM = new secret) and derives every working key with HKDF-Expand-Label, whose
info field binds output length, a protocol-prefixed label and a context (usually a
transcript hash).

## 2. Property / mechanism
- `PRK = HMAC-Hash(salt, IKM)`; absent salt = HashLen zero bytes. Verified:
  [RFC5869 §2.2, standards/rfc5869.txt:136–155].
- `HKDF-Expand(PRK, info, L)`, L ≤ 255·HashLen. Verified: [RFC5869 §2.3, rfc5869.txt:156–201].
- `HkdfLabel = uint16 length || opaque label<7..255> = "tls13 " + Label || opaque context<0..255>`;
  `Derive-Secret(S, Label, Messages) = Expand-Label(S, Label, Transcript-Hash(Messages), Hash.length)`.
  Verified: [RFC9846 §7.1, standards/rfc9846.txt:4034–4189].
- Chain: `PSK → Extract(0, PSK) = Early Secret → binder_key ("ext binder"/"res binder", "")`;
  `Derive-Secret(., "derived", "")` is the salt of the next Extract (Handshake Secret with
  the (EC)DHE secret; Main Secret with 0). Verified: [RFC9846 §7.1 Figure 5, rfc9846.txt:4034–4189].
- Rule: "one SHOULD NOT use an output of HKDF-Extract as an input to another application of
  HKDF-Extract without an HKDF-Expand in between"; repeated Expand on the same inputs is fine
  if differentiated by key and/or label. Verified: [RFC9846 App. F.1.1, rfc9846.txt:6645–6670].
- Traffic keys: `[sender]_write_key/iv = Expand-Label(Secret, "key"/"iv", "", len)`, one
  secret per sender. Verified: [RFC9846 §7.3, rfc9846.txt:4211–4250].
- Finished key: `Expand-Label(BaseKey, "finished", "", Hash.length)`, BaseKey = the sender's
  handshake traffic secret. Verified: [RFC9846 §4.5 table, rfc9846.txt:2722–2782; §4.5.3, rfc9846.txt:3109–3169].
- NIST view: two-step (extraction-then-expansion) KDF. [SP 800-56C r2 §5, text 931–955] — heading verified, body not read.

RFC 8446 equivalents (obsoleted): §7.1 = rfc8446.txt:5047–5241, §7.3 = 5271–5304, §4.4.4 = 3945–4020.

## 3. Assumptions
HMAC-SHA-256 behaves as a PRF; secrets fed as IKM have enough entropy; every label/context
pair under one secret is unique; lengths are bound in the info field.

## 4. Impact when violated
Label or context collision → two "different" keys are equal (key reuse across purposes).
Extract→Extract without Expand → leaves the analysed TLS structure (F.1.1); a concrete break
is not implied, but published TLS 1.3 analyses no longer apply as-is (unverified claim about
the analyses: see `dfgs-tls13-2020`, not read).

## 5. Sources
RFC 9846 §7.1, §7.3, §4.5, §4.5.3, App. F.1.1 · RFC 5869 §2.2, §2.3, §3 · SP 800-56C r2 §5.

## 6. Where to check in Bridgey
Cards do not describe the current state of any Bridgey document — read the document itself.
- QR pairing spec §5.1–§5.2 (key schedule), compared line by line with RFC 9846 Figure 5:
  label prefix and HkdfLabel layout; the empty-context value; every Extract followed by an Expand
  (App. F.1.1); one secret per sender for key/iv/finished (§7.3, §4.5); distinct labels and
  lengths for every output of the same secret.
- Legacy reconnect key derivation (`ProtocolCrypto.swift`, `PairingCoordinator.kt`) — same questions.
- Note: labels longer than 12 bytes cost one extra hash block (RFC 9846 §7.1) — performance only.

## 7. Open questions
- Values derived directly from the main secret instead of via an exporter secret
  ([RFC9846 §7.5, rfc9846.txt:4299–4333], heading verified, body not read) — declared as a deviation?
- Is a symbolic model of the modified schedule planned (QR OQ-1)?
