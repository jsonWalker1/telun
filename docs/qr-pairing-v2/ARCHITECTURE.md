# QR Pairing v2: architecture

Status: PROPOSED. Nothing here is decided or implemented. Labels as in [README.md](README.md).

## 1. Goals and constraints

Goals (unchanged in spirit from v1):

- G1 A network attacker who never saw the QR cannot complete pairing with either device.
- G2 The phone pairs only with the Mac whose screen it scanned.
- G3 The Mac pins only a phone that held the QR and holds its private identity key.
- G4 A QR is usable once and for a short time.
- G5 Nothing is persisted until both sides verified the whole exchange and the Mac user accepted.
- G6 The pairing path cannot be used to bypass the normal mTLS authorization.

New constraints from the TLS plan:

- C1 The transport is TLS 1.3 only. No resumption, no 0-RTT.
- C2 The device identity is a P-256 key in hardware-backed storage (Secure Enclave on the Mac, Android
  Keystore on the phone). Private keys never leave it.
- C3 Pins live in the Trust Registry. After pairing, every connection is mTLS against those pins.
- C4 The phone's key at first contact is unknown to the Mac, so the pairing path must accept an
  unknown client certificate. That is the one place where TLS does not authenticate the peer.
- C5 BLE and UDP are out of scope (BLE is deferred by the owner until after TLS).

## 2. What the QR contains

Proposed payload (version 2). Version 1 is `bridgey://pair?v=1&p=&s=&m=&f=` (VERIFIED,
`QrPairingV1.swift:29`).

```
bridgey://pair?v=2&p=<pid>&s=<ps>&m=<mid>&f=<fp>
```

| Key | Content | Size | Public or secret | Purpose |
|---|---|---|---|---|
| `v` | the digit `2` | 1 char | public | version; a v1 scanner reports "update"; a v2 scanner rejects `v=1` for TLS pairing |
| `p` | `pid`, from the platform CSPRNG | 16 B | public handle | the Mac finds the right offer; not a secret, appears in M1 |
| `s` | `ps`, from the platform CSPRNG | 32 B, 256 bit | **secret** | keys the binder, the MACs and the check code; never sent |
| `m` | `mid`, the 16 bytes of the Mac deviceId UUID | 16 B | public | the phone resolves the Mac through discovery |
| `f` | `fp`, fingerprint of the Mac's TLS/identity public key (section 3) | 32 B | public | the phone authenticates the Mac's TLS certificate against it |

- Everything stays ASCII, base64url without padding, fixed key order, strict grammar (as in v1,
  `QrPairingV1.scan`), at most 200 bytes. Estimated length: prefix 17 plus four fields: about 190 bytes.
  This is an estimate (INFERRED) to be checked when vectors exist.
- Never in the QR: a private key, the Mac name, an IP address. Whether a port or a service name is in
  the QR is an open question (section 6.4, OQ-6).
- `ps` is the only secret. If someone photographs the QR they hold `ps` for the rest of its life
  (threat T-05 in [THREAT_MODEL.md](THREAT_MODEL.md)).
- Generation: `SecRandomCopyBytes` on the Mac with the error checked; `SecureRandom` on Android.
  RNG failure aborts offer creation (VERIFIED for the Mac in v1).

### 2.1 Lifetime and consumption (same as v1 unless noted)

| Rule | Value | v1 status |
|---|---|---|
| Lifetime | 120 s on a clock that counts sleep | VERIFIED (`QrPairingResponder.swift:144`) |
| Single use | the offer locks at the first M1 whose binder verifies, whatever happens later | VERIFIED (`receiveInit`) |
| Invalid on | cancel, window closed, sleep, screen sleep, screen lock, quit, identity change, forget of the target, five bad binders | DOCUMENTED, partly VERIFIED |
| Persistence | none; a restart ends the offer | VERIFIED for the Mac |
| Parallel use | one active offer per Mac; "New Code" ends the old one first | VERIFIED (`start` calls `reset`) |
| Expiry check | on every M1 with the sleep-aware clock | VERIFIED (line 255) |

New in v2 (PROPOSED): the pairing listener (section 5) opens with the offer and closes at every
terminal state. The offer's end therefore also ends the network exposure.

## 3. What `fp` identifies and how it is computed

### 3.1 Today

`mfp = SHA-256(X9.63 point, 65 bytes)` of the Mac identity key (VERIFIED, `QrPairingResponder.swift:209`;
Mac pin format `base64(X9.63)`). It identifies a key, not a device and not a certificate.

### 3.2 Proposed

`fp = SHA-256( SPKI DER of the key )`, where the SPKI is the canonical 91-byte structure for an
uncompressed P-256 point:

```
SPKI (91 bytes) = PREFIX (26 bytes) || 04 || X (32 bytes) || Y (32 bytes)
PREFIX = 30 59 30 13 06 07 2A 86 48 CE 3D 02 01 06 08 2A 86 48 CE 3D 03 01 07 03 42 00
```

The prefix is the standard `id-ecPublicKey` plus `prime256v1` header followed by a BIT STRING of 66
bytes (INFERRED from the ASN.1 structure; it must be pinned by a test vector produced by an
independent tool before use, see TEST_PLAN U-FP-01).

Why SPKI and not the raw point:

| Aspect | X9.63 hash (today) | SPKI DER hash (proposed) |
|---|---|---|
| Security | identical: both are an injective encoding of the same key; an attacker needs a preimage | identical |
| TLS fit | a certificate exposes its SPKI; the point has to be extracted | the phone hashes the certificate's SPKI bytes directly, in the TLS verify callback, before sending anything |
| Tooling | custom | the common "pin-sha256" form; checkable with OpenSSL |
| Registry | stores the full key as base64 X9.63 | unchanged: the registry may keep the full key; only the QR carries a hash |

Rules that make the encoding unambiguous (PROPOSED, mandatory):

1. The verifier accepts only an SPKI that is exactly 91 bytes, starts with the 26-byte prefix, and
   contains an uncompressed point that passes the point validation of v1 (`hasValidPointEncoding` plus
   the curve check, VERIFIED on the Mac). Explicit curve parameters, compressed points, other curves,
   extra extensions in the SPKI: reject. This closes the "one key, many encodings, many hashes" gap.
2. The hash is computed over those exact bytes; no re-encoding by a library.
3. Android: `PublicKey.getEncoded()` for an EC key returns an X.509 SPKI (DOCUMENTED Java behaviour);
   apply rule 1 to it anyway. Apple: CryptoKit `derRepresentation` of a P-256 public key (DOCUMENTED);
   or prefix plus the X9.63 point. Cross-platform equality of the hash is a spike item (SP-04).
4. No domain separation is needed: the hash is a pin, not a signed object, and it is only compared.
5. The phone compares `SHA-256(cert SPKI)` to `fp` **inside the TLS verification callback**, so a wrong
   server is dropped before any application byte, including the binder, is sent.

Consequences:

- The QR format changes (`v=2`, new `fp` definition); the v1 vectors cannot be reused for `fp`; new
  vectors and an independent reference are needed ([TEST_PLAN.md](TEST_PLAN.md), U-FP series).
- `fp` is only meaningful together with a certificate whose key equals the identity key (variant A,
  section 4). Under variant B it must name the TLS key and the transcript must bind the identity
  signature to it (PROTOCOL section 9).

## 4. Keys and where they live

### 4.1 Today (VERIFIED unless noted)

| | Android | Mac |
|---|---|---|
| Identity key | AndroidKeyStore, alias `bridgey.identity.p256.v1`, SIGN and VERIFY, SHA-256, secp256r1 (`IdentityKey.kt:139`) | CryptoKit `SecureEnclave.P256.Signing.PrivateKey`, stored as the opaque blob `TSE1 ‖ SHA-256(blob) ‖ public key ‖ blob`, access after first unlock, this device only (`IdentityKey.swift:60`); software key as fallback |
| Certificate | the Keystore keeps a self-signed certificate for the alias (`store.getCertificate(alias)` is used, `IdentityKey.kt:95`) | none |
| Trust Registry | SharedPreferences `bridgey.trust`, app-private, not encrypted | Keychain `dev.bridgey.mac.trust` / `trusted-devices-v1`, after first unlock, this device only |

### 4.2 Proposed for TLS (variant A: the identity key is the TLS key)

| | Android | Mac |
|---|---|---|
| TLS key | the existing identity key; Keystore signs inside the secure hardware. TLS 1.3 needs ECDSA with P-256 and SHA-256 (`ecdsa_secp256r1_sha256`), which the key already allows | **a new key** as a Keychain `SecKey` in the Secure Enclave with a certificate, forming a `SecIdentity`; software key as fallback |
| Certificate | self-signed, from the Keystore, or one built at first use | self-signed X.509 built at first use (no public Apple builder API; options in SPIKE_PLAN SP-02) |
| Pin check | custom trust manager: SHA-256 of the peer SPKI against the registry | `sec_protocol_options_set_verify_block` comparing the peer SPKI to the registry |
| Registry | unchanged | unchanged (Keychain) |

Open facts (UNKNOWN until the spike):

- Whether the existing CryptoKit Secure Enclave blob can be exposed as a `SecKey`/`SecIdentity`. As far
  as the CryptoKit API goes it cannot (DOCUMENTED API surface; INFERRED). If not, the Mac needs a new
  key, a new `mfp`, and every phone must pin it: re-pairing.
- Whether Secure Enclave keys created with `SecKeyCreateRandomKey` work for this app's signing and
  entitlements on macOS without the data-protection keychain requirement (UNKNOWN; SP-02).
- Whether Conscrypt (Android 16) signs the TLS 1.3 CertificateVerify with an AndroidKeyStore key
  through a custom key manager (DOCUMENTED as supported; UNKNOWN on the S23; SP-03).

### 4.3 Variant B (for comparison)

A separate TLS key, and a signature by the identity key over data that covers both TLS key
fingerprints, the roles and the device ids, sent inside the channel. It avoids re-pairing and
needs no new Mac identity, but adds a new protocol message, requires a TLS exporter whose
cross-platform equality is unverified (Android `exportKeyingMaterial` is API 31 and above, `minSdk` is 26),
and had defects in the earlier design (`plan/specs/tls13-t0-discovery.md` section 6.2: role-relative
SPKI order, undefined channel instance, missing acknowledgement). For pairing, B means the QR's `fp`
must name the TLS key and M3/M4 must carry the identity key and a signature that binds it.
Recommendation of this research: **variant A**, because it needs the least new protocol surface, and
the cost is a one-time re-pairing before the beta. The owner decides.

## 5. How pairing fits TLS 1.3

### 5.1 The unavoidable asymmetry

At first contact TLS can authenticate only one side:

- **Mac to phone: yes.** The phone knows `fp` from the QR. The Mac's certificate is accepted only if
  `SHA-256(SPKI) == fp`. The Mac proves possession of the key with the TLS CertificateVerify.
- **Phone to Mac: no.** The Mac has no pin for the phone. At the TLS layer it must accept any
  self-signed P-256 certificate. The phone is authenticated later by knowledge of `ps`, possession of
  its key (signature), the check code and the Mac user's explicit accept.

This is the one deliberate hole in mTLS, and the rest of the design exists to keep it small.

### 5.2 One listener or two (the recommendation)

Three ways to separate the pairing path from the normal path:

| Option | How | Strength | Weakness |
|---|---|---|---|
| (a) ALPN only | same port 42458; ALPN `telun-pair/1` against `telun/1`; the verify callback behaves differently by ALPN | no extra port | the normal listener is then exposed to unknown client certificates at the TLS layer all the time; a bug in the ALPN branch silently opens the main path; whether the negotiated ALPN is visible inside the verify callback is UNKNOWN on both platforms |
| (b) separate port, plus own ALPN | a second listener that exists only while an offer is live, with its own TLS configuration; ALPN `telun-pair/1`; the main listener refuses that ALPN, the pairing listener refuses `telun/1` | the main listener never accepts an unknown client key; the pairing code is isolated; the listener lifetime equals the offer lifetime | needs port discovery |
| (c) separate port, no ALPN | as (b) without ALPN | simpler | no cross-check: a client of the wrong kind is not detected at the TLS layer |

**Proposal: (b).** Invariants (PROPOSED; each has tests in the plan):

- I1 The pairing listener exists only between "offer SHOWING" and a terminal state.
- I2 The main listener requires a client certificate and accepts only SPKIs in the Trust Registry, with
  no exception. Nothing in the pairing code can change that.
- I3 The pairing listener accepts only messages `qrpair.*`. Anything else closes the connection.
- I4 A pairing connection never carries application traffic. When it ends, normal traffic starts on a
  new connection to the main listener, which authenticates by pin.
- I5 Only `replacePin` (compare-and-set) writes a pin. No other code path creates a pin from a pairing
  connection.
- I6 A session opened on the pairing listener has no identified peer. Routing, delivery and feature
  code see no peer until pairing completes, and even then only through the main listener.
- I7 There is at most one live pairing session (v1: at most one session in mode `qr`).

### 5.3 Finding the pairing listener

The phone resolves the Mac by `mid` through discovery in v1 (`_bridgey._tcp`, TXT `id`), and the QR
holds no endpoint (DOCUMENTED, spec 3.1). For a separate port the phone needs the port. Options:

| Option | Detail | Cost |
|---|---|---|
| (i) advertise a second service `_bridgey-pair._tcp` while the offer is live, TXT `id` = Mac deviceId | the phone browses for it, matches `id` with `mid` | whether Android NSD handles a second service type and the timing is UNKNOWN; the LAN sees that a pairing is running (the secret stays secret) |
| (ii) add `&t=<port>` to the QR | an ephemeral port chosen when the offer starts | the QR grows by a few bytes; the port is a hint only, as the discovery host is in v1; a QR with a port conflicts with the v1 rule "no port in the QR", which is a v1 decision, not a security property |
| (iii) fixed pairing port | one well-known port, open only during an offer | simplest; a scan of the port reveals an offer window; collision with another process possible |

Not decided. Recommended for the first spike: (ii), because it has no discovery dependency (OQ-6).

### 5.4 TLS parameters on the pairing listener (PROPOSED)

- TLS 1.3 only (minimum and maximum), cipher suites as the platform default for 1.3.
- ALPN `telun-pair/1`.
- Server certificate: the Mac's TLS identity (variant A: its identity key).
- Client certificate: requested and required. Any self-signed certificate whose SPKI is a valid
  91-byte P-256 SPKI is accepted at the TLS layer. **No trust decision is made at this layer.** The
  certificate's SPKI hash is read and passed to the application as `tlsPeerSpki`.
- No session tickets, no PSK, no 0-RTT on either listener.
- Validity dates, issuer and names are ignored; the pin is the only criterion. (Risk: none for
  authenticity because the key is pinned; a note for the reviewer.)
- Limits as in v1: at most one qr session, small line limit, 15 s steps, admission caps by address.

### 5.5 What happens after pairing

1. Both sides write their pin (v1 order: phone after verifying M5, Mac after verifying M6).
2. The pairing connection is closed. v1's hand-over of a `session_key` and a `session_id` into the old
   record layer is **removed** (the old record layer disappears with TLS).
3. The phone dials the main listener with mTLS. If the Mac wrote its pin, the handshake succeeds; this
   is the v2 replacement of v1's FINISHING step ("the Mac's first message proves it pinned").
4. The phone shows "Paired" when that first mTLS connection is established, or "Mac did not finish
   pairing" after 15 s (v1 rule A-7 carried over).

## 6. Authenticating the first connection: options compared

The question: how does the Mac know that the party on the pairing connection is the phone of the
person who scanned the QR, given that TLS cannot tell it, and without assuming that "send `ps` inside
TLS" is enough?

Why plain "send `ps` inside TLS" is not the design:

- `ps` would reach the Mac in the clear at the application layer. It is a bearer secret there: any
  logging, crash dump or relay of that value is a leak, and a Mac process bug that echoes it reveals it.
- It is not bound to the TLS keys. The same value is valid on any connection, so it protects only
  against parties who do not know it; it adds nothing against a relay of a connection that the phone
  opened to the right server (the phone only talks to a certificate matching `fp`, so an on-path
  attacker cannot terminate TLS, but that property comes from `fp`, not from the secret).
- It gives no proof of the phone's key. The Mac still has to learn and bind the key.
- It cannot produce a check code or session keys that depend on both sides.

### 6.1 Candidates

| | O1 `ps` sent inside TLS | O2 challenge-response bound to both TLS keys (the family of R1 and R2) | O3 PAKE (SPAKE2+, CPace, OPAQUE) | O4 TLS 1.3 external PSK with certificates | O5 Noise XXpsk or IKpsk | O6 user-compared code (SAS) only |
|---|---|---|---|---|---|---|
| Secret revealed to peer | yes | no | no | no | no | no |
| Binds to the TLS keys | no | yes (the transcript holds both SPKI hashes) | only with channel binding to be designed | inside TLS | own channel | no |
| Authenticates the Mac | by `fp` through TLS | by `fp` through TLS, plus signature | needs `fp` too | TLS plus certificate | Noise static key | needs `fp` |
| Authenticates the phone | by knowing `ps` | by MAC of `ps` over the transcript, plus key possession | by password-equivalent | PSK | PSK | by human |
| Offline guessing of `ps` | not applicable at 256 bits | not applicable at 256 bits | designed for low entropy; unnecessary at 256 bits | PSK-bound | PSK-bound | n/a |
| Platform support | TLS only | HMAC, HKDF, ECDSA: all present on both platforms | no PAKE in CryptoKit or in the Android platform; needs a library or own code (UNKNOWN maturity) | Apple TLS 1.3 external PSK: UNKNOWN; Android: only the legacy TLS 1.2 PSK API | libraries exist (Snow); P-256 is not in the spec | possible |
| New protocol to review | tiny, but weak | v1 reused (R1) or a smaller new one (R2) | large | combination of PSK and certificate authentication that RFC 9846 appendix F.1 says not to do unless another specification allows it (DOCUMENTED in v1 spec section 2) | large | n/a |
| Complexity | lowest | medium | high | medium, but unavailable | high | low |
| Implementation risk | misuse of a bearer secret | binding mistakes (order, roles, missing items) | wrong parameters, small-subgroup or encoding bugs | platform gaps | cross-platform state-machine drift | humans skip comparisons |
| Android and macOS compatibility | yes | yes | needs new code on both | doubtful | needs a library on both | yes |

### 6.2 Assessment

- **O1** is dropped as the design. It could still be used as a documented minimal fallback only if
  every other option fails, with the loss of the properties listed above.
- **O3 PAKE** answers a question that does not arise: `ps` has 256 bits of entropy, so there is nothing
  to protect against offline guessing. It would matter only if the owner later wants a typed short
  code (v1 decision D5 excludes a non-camera path). Then CPace or SPAKE2+ would be the route and
  would need a new review. Not recommended now.
- **O4** is not available on the platforms (and v1 already noted the RFC 9846 F.1 issue).
- **O5** was rejected in v1 for the same reason as before (Noise DH is Curve25519 or Curve448; the
  identities are P-256) and the TLS decision makes it moot for TCP.
- **O6** is already part of v1 (check code, "click Accept on the phone") and stays as an additional
  layer, not as the primary authentication.
- **O2** is the recommended family. Two concrete forms:
  - **R1 (recommended first):** the v1 messages M1 to M6 and their key schedule, carried inside TLS,
    with the TLS key fingerprints added to the transcript context and the old hand-over removed.
    Least new cryptography; reuses the reviewed construction and its vectors as a base.
  - **R2 (alternative):** a smaller exchange that drops the application-layer ECDH, the encrypted
    records and the signatures, and relies on TLS for confidentiality and for the Mac's
    authentication, keeping only a binder and Finished-style MACs keyed from `ps` over a transcript
    that includes both SPKI hashes. Less code; a new construction that needs its own review. Sketch in
    [PROTOCOL.md](PROTOCOL.md) section 10.

R1 does double encryption (TLS plus the one-record AEAD) and double signatures (TLS CertificateVerify
plus `SIG_M`/`SIG_P`). That is redundancy, not a weakness, and it removes dependence on exporter
equality between platforms. The cost is code size, and that is why R2 is kept as a later
simplification, to be decided after the first review.

## 7. Migration and compatibility (PROPOSED, with open questions)

- A v1 build and a v2 build cannot pair with each other (different QR version, different transport).
- Existing v1 pairs use legacy reconnect over plain TCP and keep working until the TLS cutover.
- Variant A needs a new Mac key. Every phone's pin of that Mac becomes invalid for TLS. The Android
  phone's key stays; the Mac's pin of the phone stays valid.
- Using the v1 `repair(target)` mode for this would, on the phone, be a *replacement* (different key)
  and would reset per-device settings (v1 decision D6). That may be the wrong semantics for a planned
  key change. Open question OQ-3 in [OPEN_QUESTIONS.md](OPEN_QUESTIONS.md).
- Before the beta there are no external users (project notes: free three-month beta ahead), so a clean
  re-pairing is acceptable. After it, a migration protocol would be needed (a signed key-rotation
  statement by the old key; v1 roadmap item 5, not implemented).

## 8. Out of scope

BLE pairing and BLE link (owner: after TLS), UDP, a cloud rendezvous, Mac to Mac pairing, a
non-camera path, record layer v2 for BLE.
