# Key-compromise impersonation (KCI)

> Card = navigation aid, not an authority. Written 2026-10-31.

## 1. Summary
After stealing party A's long-term secret, the attacker impersonates *other* parties **to A**.
KCI resistance means A's own compromise does not break A's authentication of its peers.

## 2. Mechanism / property
- Definition: "compromising the long-term secret of one actor should not break that actor's
  authentication of their peer"; e.g. a stolen client signing key must not allow impersonating
  servers to that client. Verified: [RFC9846 App. F.1, rfc9846.txt:6453–6644] (cites [HGFS15]).
- Noise: payload authentication based on static-static DH (`ss`) is KCI-vulnerable (source
  property 1). Verified: [Noise rev34 §7.7, protocols/noise.md:943–1122].
- X3DH: compromise of prekey private keys can enable KCI until the prekey is replaced.
  Verified: [X3DH §4.6, protocols/signal-x3dh.txt:193–204].

## 3. Preconditions
Peer authentication relies only on a secret the victim also holds (shared symmetric key,
static-static DH) rather than on the peer's own private key.

## 4. Impact
Attacker with A's key poses as any peer to A.

## 5. Sources
RFC 9846 App. F.1 · Noise §7.7 · X3DH §4.6. Not local: Hlauschek et al. WOOT 2015 (`hlauschek-kci-2015`).

## 6. Where to check in Bridgey
- QR pairing: for each direction, which secret authenticates the peer — the peer's own private
  key, the shared QR secret, or both? Walk through: stolen phone key; stolen Mac key; known QR secret.
- Anyone holding the QR secret can act as "a phone" towards the Mac until the offer locks — how
  is that bounded (lifetime, single use, user Accept, check code)?
- Legacy reconnect handshake: KCI properties are not covered by the QR spec.

## 7. Open questions
- Should the threat model list KCI explicitly for both the QR and the legacy handshake?
