# Downgrade (version / mode rollback)

> Card = navigation aid, not an authority. Written 2026-10-31.

## 1. Summary
An attacker makes two capable peers fall back to a weaker protocol version, mode or algorithm
than they would choose without interference.

## 2. Mechanism / property
- Property: parameters "should be the same as if the peers had been communicating in the absence
  of an attack". Verified: [RFC9846 App. F.1 "Downgrade Protection", rfc9846.txt:6453–6644].
- TLS 1.3 servers negotiating ≤ TLS 1.2 put a sentinel in the last 8 bytes of ServerHello.random
  (`44 4F 57 4E 47 52 44 01` / `…00`); TLS 1.3 clients MUST check it; the TLS ≤ 1.2 ServerKeyExchange signature
  covers both randoms, so the sentinel cannot be removed undetected (not with static RSA). Verified: [RFC9846 §4.2.3, rfc9846.txt:1329–1443].
- Version negotiation via `supported_versions`. Heading verified: [RFC9846 §4.3.1, rfc9846.txt:1705–1764].
- Backward-compatibility restrictions. Heading verified: [RFC9846 App. E.5, rfc9846.txt:6405–6442].
- Noise: if the protocol choice came from earlier negotiation not in the prologue, "a rollback
  attack might be possible". Verified: [Noise rev34 §14, protocols/noise.md:1826–1921].
- New protocols using TLS must require TLS 1.3. Heading verified: [RFC 9852, standards/rfc9852.txt].

## 3. Preconditions
Peers support more than one version/mode; the choice is made from unauthenticated data, or
the authenticated transcript does not include what was offered.

## 4. Impact
Peers run the weakest mode both accept (e.g. a legacy pairing with offline-grindable codes).

## 5. Sources
RFC 9846 App. F.1, §4.2.3, §4.3.1, App. E.5 · Noise §14 · RFC 9852.

## 6. Where to check in Bridgey
- Which message decides the session mode (legacy vs QR) and is that decision authenticated or
  bound into the transcript? Can an attacker strip or rewrite it?
- Is the protocol version bound in the transcript/context?
- Can either platform still accept a *new* legacy pairing when QR is available? Any exception
  based on unauthenticated data (mDNS TXT `platform`, version fields)?
- Old-peer behaviour: what does an old Mac/phone do with the new message kinds, and does the
  fallback path leak or weaken anything?

## 7. Open questions
- Is there a negative test for "attacker rewrites the first message kind"?
