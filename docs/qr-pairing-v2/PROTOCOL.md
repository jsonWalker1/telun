# QR Pairing v2: protocol proposal

Status: PROPOSED, not implemented, **not reviewed by a cryptographer**. Everything in this file needs
independent cryptographic review before use. Labels as in [README.md](README.md).

This file specifies proposal **R1**: the v1 handshake, carried inside TLS 1.3 on a pairing-only
listener, with the TLS key fingerprints added to the transcript and the v1 session hand-over removed.
It is written as a delta over `docs/QR_PAIRING_V1.md` sections 3 to 5, whose byte-level definitions
are VERIFIED against `QrPairingV1.swift` (section 3 of [CURRENT_STATE_V1.md](CURRENT_STATE_V1.md)).
Where this file says "as v1", the v1 definition applies unchanged. Section 10 sketches the
alternative R2. Section 9 notes what changes under variant B.

Assumed architecture: variant A (the TLS key is the identity key), see ARCHITECTURE sections 4 and 5.

## 1. Roles and layers

```
Phone (initiator, TLS client)        Mac (responder, TLS server)
  |  TCP connect to the pairing listener
  |  TLS 1.3: ClientHello ALPN telun-pair/1
  |<------------- ServerHello, EncryptedExtensions, CertificateRequest
  |<------------- Certificate (Mac), CertificateVerify, Finished
  |   phone: SHA-256(Mac cert SPKI) must equal fp  (else abort, nothing sent)
  |-------------> Certificate (phone), CertificateVerify, Finished
  |   Mac: any valid 91-byte P-256 SPKI accepted at the TLS layer; hash kept as spki_P
  |  application layer: qrpair.* lines (NDJSON), M1 .. M6
```

Fixed roles as in v1: the phone is the initiator and the TLS client; the Mac is the responder and
the TLS server. A phone never listens for pairing; a Mac never initiates it (v1 section 7.1).

## 2. TLS requirements on the pairing connection

| Requirement | Value |
|---|---|
| Version | TLS 1.3 only |
| ALPN | `telun-pair/1`; any other value closes the connection |
| Server certificate | self-signed, key = the Mac identity key (variant A); accepted by the phone only if `SHA-256(SPKI) == fp` |
| Client certificate | required; self-signed P-256; any valid 91-byte SPKI accepted at the TLS layer |
| Resumption, tickets, PSK, 0-RTT | disabled |
| Signature algorithm | `ecdsa_secp256r1_sha256` |
| Validity dates, names, issuer | not evaluated |
| Application data before the Finished messages | none |

An SPKI is acceptable only if it is exactly 91 bytes with the 26-byte prefix of ARCHITECTURE
section 3.2 and a valid uncompressed P-256 point (v1 `hasValidPointEncoding` and the curve check).
Anything else aborts the handshake.

The TLS layer passes two values up: `spki_M = SHA-256(Mac cert SPKI)` and `spki_P = SHA-256(phone cert
SPKI)`, each as seen by the local endpoint from the actual certificates of this connection.

## 3. Message framing

As v1 (VERIFIED, `QrPairingMessage` and `StrictJSON`):

- one JSON object per line, UTF-8 restricted to printable ASCII 0x20 to 0x7E, checked on the raw bytes;
- exact key sets per kind; unknown or duplicate keys rejected; strings without escapes;
- binary values standard base64 with padding, canonical, of exact size; `sessionId` is the lowercase
  canonical handshake id `hsid` of the phone's choice;
- kinds `qrpair.init`, `qrpair.resp`, `qrpair.mac_auth`, `qrpair.phone_auth`, `qrpair.done`,
  `qrpair.reject`;
- line limit: v1 used 65,536 bytes; PROPOSED for v2: 4,096 bytes (the largest message is about 300
  bytes). Needs a decision (OQ-12).

Changes: `v` in M1 is the number `2`. `qrpair.reject` is now sent inside TLS, so it is confidential
but still unauthenticated at the application layer, and the phone still uses it only to choose a
message.

## 4. Canonical transcript

```
item(tag, value) = tag (1 B) || len(value) (2 B, big-endian) || value        as v1
CTX2 = item(0x01, "bridgey-qr2") || item(0x02, 0x02) || item(0x03, pid) || item(0x04, mid)
     || item(0x05, fp) || item(0x06, hsid as 36 ASCII bytes)
     || item(0x07, spki_M) || item(0x08, spki_P)
TH(...) = SHA-256(CTX2 || T_1 || ... || T_n)
```

New items: `0x07` (the hash of the Mac's TLS certificate SPKI) and `0x08` (the hash of the phone's). Each
side fills them from its own view of the TLS handshake. If an attacker splits the connection into two
TLS sessions with different keys, the two sides compute different `CTX2` values and the binder fails.

## 5. Messages

`P` is the phone, `M` the Mac. All as v1 unless stated.

### M1 `qrpair.init` (P to M)

Fields: `kind`, `sessionId = hsid`, `v = 2`, `pid` (16 B), `ephemeralKey = eP` (65 B), `nonce = nP`
(32 B), `binder` (32 B).

```
binder = HMAC-SHA-256( binder_fin, SHA-256( CTX2 || item(0x10, eP) || item(0x11, nP) ) )
```

The Mac computes the same value with its own `spki_M`, `spki_P`. Everything else about the binder is
v1 section 5.3.

### M2 `qrpair.resp` (M to P)

`ephemeralKey = eM` (65 B), `nonce = nM` (32 B). As v1.

### M3 `qrpair.mac_auth` (M to P), encrypted

One AES-256-GCM record, key and IV from the Mac-to-phone handshake secret, AAD
`"bridgey-qr2 mac_auth" || pid`. Plaintext `ID_M || SIG_M || FIN_M` as v1. New phone checks, in this
order (before the v1 checks that follow):

1. `SHA-256(SPKI(IK_M)) == spki_M == fp`, where `SPKI(IK_M)` is the canonical 91-byte SPKI built
   from the 65-byte `IK_M`. This binds the identity key in the message to the TLS key that is on the
   wire (new in v2).
2. The v1 checks: deviceId equals `mid` by value, `SIG_M`, `FIN_M`.

Any failure: the phone closes with "This is not the Mac you scanned".

### M4 `qrpair.phone_auth` (P to M), encrypted

AAD `"bridgey-qr2 phone_auth" || pid`. Plaintext `ID_P || SIG_P || FIN_P` as v1, including the
`platform` item. New Mac check, before the v1 trust rules of section 6.4 of the v1 spec:

1. `SHA-256(SPKI(IK_P)) == spki_P`: the identity key in the message is the key of the TLS client
   certificate on this connection (new in v2).

### M5, M6 `qrpair.done`

As v1: `DONE_M` and `DONE_P`.

### `qrpair.reject`

As v1: reasons `expired_or_unknown`, `busy`, `declined`, `failed`, `unsupported`; M to P only; the
phone never sends one (it closes the connection to cancel).

## 6. Key schedule

As v1 section 5.2, with two changes:

- the label prefix is `"bridgey-qr2 "` instead of `"bridgey-qr1 "` (domain separation between
  versions);
- `CTX2` replaces `CTX` in every transcript hash.

```
ES, binder_key, Z, HS, TH2, m2p_hs, p2m_hs, key_d, iv_d, fin_d, MS, TH4, done_m2p, done_p2m   as v1
check = Expand-Label(MS, "display check", TH4, 4) -> uint32 big-endian mod 10^6                 as v1
```

**Removed:** `session_key` and `session_id` (v1 section 5.5). There is no v1 record layer to hand
over to. The pairing connection ends at the end of the pairing.

Signatures (labels changed):

```
SIG_M = ECDSA-Sign(SK_M, "bridgey-qr2 mac signature"   || 0x00 || TH(T_1, T_2, ID_M))
SIG_P = ECDSA-Sign(SK_P, "bridgey-qr2 phone signature" || 0x00 || TH(T_1, T_2, T_3, ID_P))
FIN_M, FIN_P, DONE_M, DONE_P                                                                     as v1
```

Point validation, constant-time MAC comparison, one record per direction key and the RNG rules are as
v1 (section 5.2, 5.4, D2).

## 7. Validation order on M1 (Mac)

v1 section 6.3, with a new step 0:

0. The TLS handshake completed on the pairing listener with ALPN `telun-pair/1`, a client certificate
   with a valid 91-byte SPKI, and the session is in mode `none` (no previous M1).
1. to 9. as v1: strict decode; an offer exists and has not expired; `pid` in constant time before any
   LOCKED check; offer not LOCKED; `eP` point validation; binder (computed with the connection's
   `spki_M` and `spki_P`), five failures invalidate; lock; generate `eM`, `nM`; send M2 and M3.

Every reject is followed by closing the connection. No state changes and no key is generated before
the lock.

## 8. Ending the pairing (what is written and when)

| Step | Who | What |
|---|---|---|
| 1 | Mac | user accepts after seeing the prompt; M5 sent |
| 2 | Phone | verifies M5; (variant A, mode `new`): compare-and-set pin write `replacePin(mid, expected, IK_M, name)`; on success sends M6; on failure closes ("Couldn't save the pairing") |
| 3 | Mac | verifies M6; `replacePin(deviceId, expected, IK_P, name, verifiedPlatform)` in the same step as the other pin-related state changes (v1 section 7.2); on success the offer is terminal (`PAIRED`) and the pairing connection is closed |
| 4 | Phone | dials the **main listener** with mTLS within 15 s; success proves that the Mac holds the pin; shows "Paired" |
| 5 | both | `ps`, `ES`, handshake secrets, `MS`, ephemeral keys erased (best effort) |

Rules carried over from v1 section 6.4: compare-and-set against the state observed earlier;
`created`, `refreshed`, `replaced`, `failed`; a replacement resets per-device state; nothing is
written before the points above; a failed write is a failed pairing. If M6 is lost, the phone has a pin
and the Mac has none; the fix is the same as v1: pair again in mode `new` with the same key, which the
Mac sees as a plain creation and the phone as a refresh.

## 9. What changes under variant B

If the TLS key is separate from the identity key:

- `fp` in the QR names the **TLS** key of the Mac.
- `ID_M` and `ID_P` carry both the identity key and the TLS key fingerprint; the signatures
  `SIG_M` and `SIG_P` cover the TLS key fingerprints. Item `0x07` and `0x08` already contribute to
  the transcript.
- The pins in the registry hold the identity key; the TLS key becomes a bound attribute that has to
  be re-checked on every connection (this is the earlier `tls.auth` problem: roles, order, channel
  instance, acknowledgement; ARCHITECTURE section 4.3).
- The checks in M3 and M4 become: the identity key signed a transcript that contains the TLS key
  fingerprints actually seen on the wire.

This is feasible but adds the reconnect-time binding that variant A does not have.

## 10. Alternative R2 (sketch only)

R2 drops the application-layer ECDH, the encrypted records and the signatures. It keeps `ps`-keyed
MACs over a transcript that contains both SPKI hashes. It works only with variant A, because the
TLS CertificateVerify is then the proof of possession of the identity key.

```
K0   = HKDF-Extract(salt = 0x00 * 32, IKM = ps)
K_b  = Expand-Label(K0, "bind", "", 32)
K_m  = Expand-Label(K0, "fin m", "", 32)        K_p = Expand-Label(K0, "fin p", "", 32)
K_d  = Expand-Label(K0, "done", "", 32)

CTX3 = as CTX2, label "bridgey-qr3", plus no ephemeral keys

M1 P->M: pid, hsid, nP (32 B), binder = HMAC(K_b, SHA-256(CTX3 || nP))
M2 M->P: nM (32 B), finM = HMAC(K_m, SHA-256(CTX3 || nP || nM || "mac"))
M3 P->M: phone deviceId, phone name, platform, finP = HMAC(K_p, SHA-256(CTX3 || nP || nM || ID_P))
M4 M->P: doneM = HMAC(K_d, SHA-256(CTX3 || nP || nM || ID_P || "m"))      (after the user accepts)
M5 P->M: doneP = HMAC(K_d, SHA-256(CTX3 || nP || nM || ID_P || "p"))
check = Expand-Label(K_d, "display check", SHA-256(CTX3 || nP || nM || ID_P), 4) mod 10^6
```

Properties and open points:

- The Mac is authenticated by the TLS certificate pinned to `fp`; the phone by `ps` (binder, `finP`)
  and by the TLS client key whose hash is in the transcript.
- `ps` is never sent; the MACs are keyed by values derived from it, so a recorded exchange gives
  nothing to grind (256-bit key).
- There is no forward secrecy beyond TLS's own. The pairing transcript contains no long-term secrets
  that need it.
- The security argument rests on TLS 1.3 properties (server authentication by `fp`, key possession of
  the client certificate) and on the HMAC binding. It is shorter than R1 but a new construction.
- If the owner prefers R2, it needs its own review and its own test vectors. This file does not
  specify it further.

## 11. Replay and parallel use

| Mechanism | Defends against | Where |
|---|---|---|
| TLS 1.3 record protection and fresh handshake per connection | replay of whole connections or records by a network attacker | transport |
| `fp` check in the TLS callback | a different server on the phone side | phone |
| Single-use offer locked at the first valid binder | a second device with the same QR; replay of M1 on a new connection after the offer locked | Mac, section 7 |
| `pid` and `hsid` in the context and in the binder | cross-offer and cross-connection reuse | transcript |
| Fresh `eP`, `eM`, `nP`, `nM` per attempt | replay of M2 to M6 from another attempt | transcript |
| `spki_M`, `spki_P` in the context | splitting a connection into two TLS sessions | transcript |
| Per-direction keys; one record per direction key; AAD with the label and `pid` | reflection and record reuse | v1 D2, B-4 (VERIFIED `OneShotSealer`) |
| 120 s lifetime, sleep and lock invalidation | late use of a photographed QR | Mac |
| Five bad binders end the offer | online guessing | Mac |
| State machine allows each message once, in order | duplicates and reordering | both |

A captured, valid M1 replayed to the same still-SHOWING offer requires `ps` to have been used to
build it, and that M1 is invisible to a passive observer because it travels inside TLS. A replay
after the offer locked gets `busy`. After the offer ended it gets `expired_or_unknown`.

## 12. Parts that need a cryptographer

1. The composition of a `ps`-keyed binder and MACs with certificate-based TLS authentication, plus
   identity signatures (already open question OQ-1 of v1; RFC 9846 appendix F.1 forbids combining
   external PSKs with certificates unless another specification allows it, DOCUMENTED in v1 section 2).
2. Whether adding `spki_M`, `spki_P` to the transcript is complete and unambiguous.
3. The role of the redundant signatures next to TLS CertificateVerify.
4. The removal of the v1 hand-over and what the first mTLS connection proves.
5. For R2: the whole construction.
