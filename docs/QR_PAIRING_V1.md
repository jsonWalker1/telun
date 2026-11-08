# QR Pairing v1 — protocol specification (draft, revision 3)

Status: **draft for review — not implemented, not approved.** Revision 3, 2026-11-07, against
`feature/multi-device` at `9d15faa` plus the uncommitted identity-recovery milestone (revision 2 was
against `189462f`). Nothing in this document is on the wire yet.

| Revision | Date | Change |
|---|---|---|
| 1 | 2026-10-29 | First draft |
| 2 | 2026-10-30 | Owner decisions A and B (§0); all findings of security review 1 addressed (§15); residual risks (§13) and roadmap (§14) added |
| 3 | 2026-11-07 | Owner decision C (§0): QR is the identity **recovery** mechanism and the only way a pin is replaced; a key mismatch outside QR is blocked and never offers anything (§6.4, §8.1, §10.3, §10.5). Security review 2 findings N1–N12 recorded (§15); they are still open and must be met by the implementation |

An automated review does not approve this protocol. **A human cryptographer must review §4–§6
before Bridgey with QR pairing is given to anyone other than its developer.**

Related: Security v2 research and review (Claude Docs, private), `SECURITY.md`,
`docs/protocol.md` (both still describe the six-digit code as the target design and must be
updated with the implementation, §14), `docs/security-testing.md`.

---

## 0. Owner decisions (2026-10-30)

- **Decision A — no new Mac↔Mac pairing in QR Pairing v1.** A QR-capable build cannot start or
  accept a new pairing with another Mac. Mac↔Mac pairs that are already trusted keep
  reconnecting. No exception is made on the basis of the unauthenticated mDNS `platform` value,
  and no commitment or other alternative protocol is added (§8.2).
- **Decision B — QR pairing hands over to the current v1 session.** The record layer is not
  rewritten here. The resulting residual risks F3–F5 are stated in §13, and a new record layer is
  a separate roadmap item (§14). §5.6 evaluates whether this hand-over is acceptable under these
  stated limits.

- **Decision C — QR is the recovery path; nothing remote changes trust (2026-11-07).** A paired
  device that presents a different key on a legacy reconnect is blocked: no prompt, no code, no
  "verify again", no replacement, whatever it sends. A device whose **own** identity is lost or
  unusable enters a recovery state from local evidence only (Keychain/Keystore), and its user resets
  it explicitly (new key, all its pairings removed). The peers then re-pair it: today by Forget and a
  new pairing; with QR Pairing v1 by a QR session the user starts locally (§6.4 "QR recovery"). A
  peer can neither enter nor trigger either state. The earlier six-digit re-verification
  (`9d15faa`) was removed for this reason.

Terms used throughout:
- **New pairing:** establishing trust with a deviceId that has **no pin** in the local trust
  registry. In QR builds the only way is QR Pairing v1 between a Mac and an Android phone.
- **Trusted relation:** a deviceId with a pin. Its sessions use the legacy reconnect handshake,
  which requires a signature by the pinned key. Unchanged by this document.

## 1. Summary and security goals

QR Pairing v1 replaces **new pairing** with the six-digit code. The Mac shows a QR code with a
one-time 256-bit secret and the fingerprint of its identity key; the phone scans it, connects to
the Mac over the existing TCP transport and runs a signed-and-MACed ephemeral ECDH handshake
keyed by that secret. Trust is stored only after both sides have verified each other and the Mac
user has accepted the phone.

It removes F1 (offline grinding of the six-digit code: the code is derived from the session key
alone, with no commitment, `macos/Sources/BridgeyMac/ProtocolCrypto.swift:8–27`). **It does not
make communication after pairing secure against an active network attacker**: the session then
runs on the v1 record layer with F3–F5 (§13).

| # | Goal | Mechanism |
|---|---|---|
| G1 | A network attacker who never saw the QR cannot complete pairing with either device, nor splice two sessions | Every key derives from the QR secret `ps` and the ECDH secret `Z`; binder, Finished and Done MACs (§5) |
| G2 | The phone pairs only with the Mac whose screen it scanned | `SHA-256(Mac identity key) = mfp` from the QR, plus the Mac's signature over the transcript (§4.3) |
| G3 | The Mac pins only a phone that held the QR and holds its private identity key | Binder and `FIN_P` (knowledge of `ps`), `SIG_P` (possession of the key) |
| G4 | A QR is usable once, for at most 120 s of real time, including sleep | Offer lifecycle (§6.1), sleep-aware expiry and invalidation on sleep or lock (§6.1) |
| G5 | The first message proves knowledge of `ps` before the Mac changes state or does expensive work | Binder modelled on TLS 1.3 (§5.3), validation order (§6.3) |
| G6 | Nothing is persisted until the full transcript is verified on both sides and the Mac user accepted; a failed write is a failed pairing | Pinning rules (§6.4) |
| G7 | No legacy message can start a new pairing, and no legacy message is accepted inside a QR handshake | Session mode and gate (§7.1), legacy restriction (§8.2) |
| G8 | Secrets never leave the handshake: no logs, diagnostics, crash reports, clipboard; RNG failure aborts | §9.8, §6.1 |

Non-goals: fixing F3–F6 (record layer), F7 (BLE identity disclosure), F11 (rotation), F16, N6
(deviceId claimed before signature on reconnect); new Mac↔Mac pairing (decision A); protecting
against a compromised OS or a user who scans an attacker's QR (§9).

## 2. Architecture decision

**Decision.** A key schedule and authentication pattern copied from **TLS 1.3 with an external
PSK plus signature authentication**, in a SIGMA-I ("sign-and-MAC") shape. The QR secret is the
external PSK; the phone is the TLS client (initiator), the Mac the server (responder). Roles are
fixed: a phone never responds to a QR handshake, a Mac never initiates one (§7.1).

| Element | Standard it follows | Where |
|---|---|---|
| HKDF-Extract/Expand, `Expand-Label`, `Derive-Secret`, secret chain PSK → handshake → master | RFC 8446 §7.1 | §5.1–5.2 |
| MAC over the first message keyed from the PSK, checked before any server state | TLS 1.3 PSK binder ("ext binder"), RFC 8446 §4.2.11.2 | §5.3 |
| Signature over the transcript hash with a context string | TLS 1.3 CertificateVerify, RFC 8446 §4.4.3 | §5.4 |
| MAC over the transcript with a per-direction finished key | TLS 1.3 Finished, RFC 8446 §4.4.4 | §5.4 |
| PSK plus certificate (signature) authentication together | RFC 8773 / 8773bis (cited from memory — not re-verified) | whole handshake |
| Signing the DH shares and MACing identities with a DH-derived key | SIGMA (Krawczyk, CRYPTO 2003) | §5.4 |
| Out-of-band QR carrying a secret plus the displaying device's identity | WhatsApp companion linking (white paper v9) | §3 |

**Deliberate deviations** (each needs human cryptographic sign-off, §12):

- **D1 framing.** Messages ride the existing newline-delimited JSON transport (§4). The transcript
  is a canonical binary TLV encoding (§4.2), never the JSON text.
- **D2 handshake encryption.** Each direction sends exactly one encrypted handshake record,
  AES-256-GCM with key and IV derived from that direction's handshake secret (nonce = IV,
  sequence 0, never reused because each key seals exactly one record).
- **D3 exporter into v1.** After the handshake, the v1 session key and session id are derived
  from the master secret (§5.5); the v1 record layer is then used unchanged (decision B, §5.6).
- **D4 human acceptance.** The Mac user accepts the phone, with a check code on both screens
  (§5.5, §10.3), before trust is stored.
- **D5 labels.** All labels use the prefix `"bridgey-qr1 "` instead of TLS's `"tls13 "`.

**Rejected alternatives.** Noise XXpsk/IKpsk (Noise DH is 25519/448 only; Bridgey pins P-256
ECDSA identities, so it would mean new static keys and migrating every pin — remains the
cryptographer's alternative); PAKE (built for low-entropy codes, extra dependency); real TLS 1.3
(certificates and a TLS stack in the JSON transport, still a separate pairing step); a commitment
added to the six-digit code (excluded by decision A).

## 3. QR payload and discovery

### 3.1 How the phone finds the Mac

Both apps advertise and browse `_bridgey._tcp.` (`macos/Sources/BridgeyMac/Discovery.swift:69`)
with TXT `id` = deviceId (`Discovery.swift:136`;
`platform/android/discovery/src/main/java/dev/bridgey/core/discovery/NsdDiscoveryService.kt:204–219`).
The Mac listens on TCP 42458 (`Pairing.swift:2294`). The phone resolves the Mac by the deviceId
in the QR and dials it; **no endpoint is carried in the QR**. mDNS is only a routing hint: no
mDNS value (`id`, `name`, `platform`, `type`, `version`) influences trust, role or protocol
choice. An attacker answering for the Mac's id cannot produce a signature matching `mfp` (§9.1).

### 3.2 Payload

URI, ASCII, ≤ 200 bytes, byte-mode QR, error correction M:

```
bridgey://pair?v=1&p=<pid>&s=<ps>&m=<mid>&f=<mfp>
```

| Key | Content | Encoding | Decoded size |
|---|---|---|---|
| `v` | protocol version, `1` | the single ASCII digit `1` | — |
| `p` | `pid`, pairing attempt id from the CSPRNG; a lookup handle | base64url, no padding | 16 B |
| `s` | `ps`, one-time pairing secret from the CSPRNG | base64url, no padding | 32 B |
| `m` | `mid`, the 16 bytes of the Mac's deviceId UUID | base64url, no padding | 16 B |
| `f` | `mfp` = SHA-256 of the Mac identity public key, X9.63 uncompressed 65 B (`Pairing.swift:4746`) | base64url, no padding | 32 B |

**Parsing (L8).** The phone parses the raw scanned string with this exact grammar, without any
URI library and without percent-decoding:
`"bridgey://pair?v=1&p=" B22 "&s=" B43 "&m=" B22 "&f=" B43`, where `B22`/`B43` are exactly 22/43
characters of `[A-Za-z0-9_-]` that decode to 16/32 bytes and re-encode to the same string. Key
order is fixed. Any deviation: "Not a Bridgey pairing code", nothing stored or dialled. `v` other
than `1` with an otherwise valid prefix: "Update Bridgey on this phone".

**Randomness (L2).** `pid` and `ps` come from `SecRandomCopyBytes`; a return value other than
`errSecSuccess` aborts offer creation with "Could not create a pairing code" — never a fallback
or partially filled buffer (today's `_ = SecRandomCopyBytes(...)` pattern in
`ChannelSecurity.swift:28` must not be copied). Likewise the ephemeral keys and nonces on both
platforms come from the platform CSPRNG (`SecRandomCopyBytes`/CryptoKit on the Mac,
`SecureRandom` on Android), and any failure aborts the handshake.

No expiry field (the Mac enforces expiry locally, §6.1). No signature (only checkable against
`mfp`, which travels in the same QR). **Never in the QR:** a private key, phone data, an IP
address or port, the Mac's name.

Locally verified: `CIQRCodeGenerator` produces this payload on macOS (QR version 8, 51 modules);
the app's deployment target is macOS 13 (`Package.swift:63`).

## 4. Wire protocol

### 4.1 Transport and framing

Unchanged: one UTF-8 JSON object per line over TCP, at most 65,536 bytes per line before decoding
(`Reliability.swift:4`, `Reliability.kt:11`). New kinds:

`qrpair.init`, `qrpair.resp`, `qrpair.mac_auth`, `qrpair.phone_auth`, `qrpair.done`, `qrpair.reject`

They join the core message kinds on both platforms (`coreMessageKinds`) and are governed by the
session mode and role rules of §7.1. Unknown JSON keys are rejected for `qrpair.*`. Binary values
in JSON are standard base64 with padding, canonical and of exact size.

**Session id field (L5, L9).** Every `qrpair.*` message carries the existing mandatory
`sessionId` (non-optional on the Mac). For the handshake it is `hsid`: a fresh random UUID
(lowercase, 36 characters) generated by the phone for this connection and sent in M1. It is not
derived from `pid` or `ps`, so the diagnostic session pseudonym (`sessionPseudonym(current.id)`,
4-byte SHA-256 prefix, `diagnostics/macos/RetryShadow.swift:314–316`) reveals nothing about the
QR. Every later `qrpair.*` message must repeat `hsid` exactly. **Switch point:** M1–M6 and
`qrpair.reject` use `hsid`; immediately after sending (phone) or verifying (Mac) M6, both set
`Session.id = session_id` (§5.5), and every later message uses it.

### 4.2 Canonical transcript encoding

```
item(tag, value) = tag (1 byte) || len(value) (2 bytes, big-endian) || value
CTX = item(0x01, "bridgey-qr1") || item(0x02, 0x01) || item(0x03, pid)
   || item(0x04, mid) || item(0x05, mfp) || item(0x06, hsid as 36 ASCII bytes)
```

`TH(...) = SHA-256(CTX || T_1 || ... || T_n)`. `ps` is never part of the transcript; it is key
material only. Strings are UTF-8, no normalization; invalid UTF-8 is rejected.

### 4.3 Messages

`P` = phone (initiator), `M` = Mac (responder). Sizes are exact unless a range is given.

**M1 `qrpair.init`** — P → M, plaintext, authenticated by the binder.

| JSON field | Value |
|---|---|
| `kind`, `sessionId` | `"qrpair.init"`, `hsid` |
| `v` | `1` (JSON number) |
| `pid` | 16 B |
| `ephemeralKey` | `eP`: P-256 public key, X9.63 uncompressed, 65 B |
| `nonce` | `nP`: 32 B |
| `binder` | 32 B (§5.3) |

`T_1 = item(0x10, eP) || item(0x11, nP) || item(0x12, binder)`; the binder covers
`T_1' = item(0x10, eP) || item(0x11, nP)`. `pid` and `hsid` are covered through `CTX`.

**M2 `qrpair.resp`** — M → P, plaintext: `kind`, `sessionId`, `ephemeralKey` = `eM` (65 B),
`nonce` = `nM` (32 B). `T_2 = item(0x20, eM) || item(0x21, nM)`.

**M3 `qrpair.mac_auth`** — M → P, encrypted. JSON: `kind`, `sessionId`, `record`
(ciphertext‖tag, ≤ 512 B decoded). AES-256-GCM, key `key_m2p`, nonce `iv_m2p`, AAD =
`"bridgey-qr1 mac_auth" || pid`. Plaintext `T_3 = ID_M || SIG_M || FIN_M`:

```
ID_M  = item(0x30, Mac deviceId: exact 36-char ASCII string used on the wire)
     || item(0x31, macName UTF-8, 1..64 B) || item(0x32, IK_M 65 B)
SIG_M = item(0x33, ECDSA-P256-SHA256 signature, DER, 8..72 B)
FIN_M = item(0x34, 32 B)
```

Phone checks in order: decryption; exact items, order and sizes; the deviceId string is a valid
UUID whose 16 bytes equal `mid`; `SHA-256(IK_M) = mfp`; `SIG_M`; `FIN_M`. Any failure: "This is
not the Mac you scanned", close.

**M4 `qrpair.phone_auth`** — P → M, encrypted, key `key_p2m`, nonce `iv_p2m`, AAD =
`"bridgey-qr1 phone_auth" || pid`. Plaintext `T_4 = ID_P || SIG_P || FIN_P`:

```
ID_P  = item(0x40, phone deviceId: exact 36-char ASCII string used on the wire)
     || item(0x41, phoneName UTF-8, 1..64 B) || item(0x42, IK_P 65 B)
     || item(0x45, platform: "android")
SIG_P = item(0x43, DER signature, 8..72 B)
FIN_P = item(0x44, 32 B)
```

Mac checks: decryption, items, `SIG_P`, `FIN_P`, the deviceId is a valid UUID and not the Mac's
own, platform item equals `"android"` (an authenticated statement; a Mac build never produces
M4, §7.1), then the trust rules of §6.4. Then `AWAIT_USER`.

**M5 `qrpair.done`** — M → P after Accept: `mac` = `DONE_M` (32 B), `T_5 = item(0x50, DONE_M)`.

**M6 `qrpair.done`** — P → M: `mac` = `DONE_P` (32 B), `T_6 = item(0x60, DONE_P)`.

**`qrpair.reject`** — M → P only, plaintext, **unauthenticated**, `reason` ∈
{`expired_or_unknown`, `busy`, `declined`, `failed`, `unsupported`}. The phone uses it only to
choose a message; it never changes trust and is never sent by the phone. A phone that cancels
closes the TCP connection (no unauthenticated cancel message, lesson of F14; L12).

**Identifier canonical form (L3).** Pins are stored under the exact deviceId string carried in
the authenticated `ID_M`/`ID_P` item — the string each device already sends in legacy reconnect
— and under the canonical identity-key string: standard base64 with padding of the 65-byte X9.63
key, as both platforms produce today. Comparisons of deviceIds between the QR (`mid` bytes) and
`ID_M` are by UUID value; comparisons with the trust registry are by exact string, as today.
This keeps legacy reconnect of QR-created pins working even if a device's stored id is uppercase.

## 5. Key schedule

### 5.1 Functions

Hash = SHA-256; `HKDF-Extract`/`HKDF-Expand` per RFC 5869 with HMAC-SHA-256.

```
Expand-Label(Secret, Label, Context, L) = HKDF-Expand(Secret, HkdfLabel, L)
HkdfLabel = uint16(L) || uint8(len(FullLabel)) || FullLabel || uint8(len(Context)) || Context
FullLabel = "bridgey-qr1 " || Label            (ASCII)
Derive-Secret(Secret, Label, TH) = Expand-Label(Secret, Label, TH, 32)
EMPTY = SHA-256("")
```

### 5.2 Secrets

```
ES          = HKDF-Extract(salt = 0x00 * 32, IKM = ps)
binder_key  = Derive-Secret(ES, "init binder", EMPTY)
Z           = x-coordinate of ECDH(eP, eM), 32 B big-endian
HS          = HKDF-Extract(salt = Derive-Secret(ES, "derived", EMPTY), IKM = Z)
TH2         = TH(T_1, T_2)
m2p_hs      = Derive-Secret(HS, "m2p hs", TH2)
p2m_hs      = Derive-Secret(HS, "p2m hs", TH2)
key_d       = Expand-Label(d_hs, "key", "", 32)      d ∈ {m2p, p2m}
iv_d        = Expand-Label(d_hs, "iv", "", 12)
fin_d       = Expand-Label(d_hs, "finished", "", 32)
MS          = HKDF-Extract(salt = Derive-Secret(HS, "derived", EMPTY), IKM = 0x00 * 32)
TH4         = TH(T_1, T_2, T_3, T_4)
done_m2p    = Derive-Secret(MS, "m2p done", TH4)
done_p2m    = Derive-Secret(MS, "p2m done", TH4)
```

**Point validation is a security requirement (OQ-6, L4).** Before ECDH, each side must reject a
peer ephemeral key unless: it is 65 bytes with prefix `0x04`; `0 ≤ x < p` and `0 ≤ y < p`;
`y² ≡ x³ − 3x + b (mod p)` for P-256; it is not the point at infinity. Android's current
`decodePublicKey` checks only length and prefix (`PairingCoordinator.kt:3859–3866`), so the QR
implementation must add this check explicitly and must not rely on the JCA provider. On the Mac
the check is either CryptoKit's `P256.KeyAgreement.PublicKey(x963Representation:)` — **its
validation is not verified from the repository** — or the same explicit check; implementation
must prove it with a negative test (off-curve point rejected). An all-zero `Z` aborts. The same
check is recommended for the legacy path (`PairingCoordinator.kt:3797`, `:3854`), tracked in §14.

### 5.3 Binder (first-message authentication)

```
binder_fin = Expand-Label(binder_key, "finished", "", 32)
binder     = HMAC-SHA-256(binder_fin, SHA-256(CTX || T_1'))
```

The binder binds label, version, `pid`, `mid`, `mfp`, `hsid`, `eP` and `nP` to `ps`. Validation
order on the Mac is fixed in §6.3; the binder is checked before locking the offer, generating
any key or sending anything but a `reject`. It costs one HMAC per attempt (`binder_fin` is
precomputed when the offer is created), so wrong attempts are cheap.

### 5.4 Signatures and Finished

```
SIG_M  = ECDSA-Sign(SK_M, "bridgey-qr1 mac signature" || 0x00 || TH(T_1, T_2, ID_M))
FIN_M  = HMAC-SHA-256(fin_m2p, TH(T_1, T_2, ID_M, SIG_M))
SIG_P  = ECDSA-Sign(SK_P, "bridgey-qr1 phone signature" || 0x00 || TH(T_1, T_2, T_3, ID_P))
FIN_P  = HMAC-SHA-256(fin_p2m, TH(T_1, T_2, T_3, ID_P, SIG_P))
DONE_M = HMAC-SHA-256(done_m2p, TH4)
DONE_P = HMAC-SHA-256(done_p2m, TH(T_1, ..., T_4, T_5))
```

P-256 ECDSA with SHA-256, DER, existing identity keys (`Pairing.swift:4751`,
`PairingCoordinator.kt:3904–3908`). The contexts differ from `bridgey-auth-v1` and
`bridgey-ble-auth-v1`, so no signature crosses protocols. `SIG_P` covers `T_3` including `IK_M`,
so there is no unknown-key share. All MACs are compared in constant time.

### 5.5 Check code and hand-over to the v1 session

```
check       = Expand-Label(MS, "display check", TH4, 4) → uint32 big-endian mod 10^6, shown "123 456"
session_key = Derive-Secret(MS, "v1 session key", TH4)            32 B → Session.pairingKey
sid_bytes   = Expand-Label(MS, "v1 session id", TH4, 16)
sid_bytes[6] = (sid_bytes[6] & 0x0F) | 0x40;  sid_bytes[8] = (sid_bytes[8] & 0x3F) | 0x80
session_id  = lowercase 8-4-4-4-12 hex of sid_bytes                → Session.id
```

**Check code (M5).** The Mac shows `check` in its Accept/Decline prompt; the phone shows the same
value after sending M4 (it knows `TH4` then). Its purpose is to detect the A3 race (§9.5): if the
phone in the user's hand shows no code or a different code, the user declines. It is not a MITM
defence and not a secret; it is derived from `MS`, so an attacker without `ps` and `Z` cannot
predict it, and grinding it gains nothing because MITM is already excluded by §5.4. The UI must
not present it as the old pairing code (§10.3).

The UUID shape is required because the input and video channels convert the session id to 16
bytes (`ChannelSecurity.uuidToBytes`, `ChannelSecurity.swift:61`).

### 5.6 Is the hand-over to v1 acceptable? (decision B)

Evaluation, under the explicitly accepted limits of §13:

- **Key independence.** `session_key` is a separate `Derive-Secret` output with its own label.
  Whatever the v1 record layer does with it cannot reveal `ps`, `HS`, `MS`, the handshake keys,
  the check code or the identity keys. The pins and the authentication result stay sound.
- **Same exposure as today, not more.** A v1 session keyed by `session_key` has exactly the
  properties of a legacy-keyed v1 session: one AES-256-GCM key for both directions, random 96-bit
  nonces, no AAD, `kind`/`messageId`/`sessionId` outside the AEAD (`ProtocolCrypto.swift:51–69`,
  `PairingCoordinator.kt:3831–3840`). So F3 (in-session replay), F4 (reflection) and F5
  (unauthenticated metadata and plaintext control messages) apply unchanged (H2).
- **Nonce reuse.** Random 96-bit nonces under one key are safe up to roughly 2^32 records; a
  session is far below (a 10 GB transfer is about 4.4·10^5 records of 24 KB). Every reconnect
  derives a new key. No rekey is required for v1 (L13, accepted risk; tracked in §14).
- **Input/video channel keys** are per direction and derived from `pairingKey` and the session id
  (`ChannelSecurity.deriveChannelKey`); the UUID-shaped `session_id` keeps them working.
- **Distinguishing QR keys from legacy keys** is not needed on the wire: both are session keys of
  one session. Locally the session records `origin = qr` for diagnostics only.

Conclusion: the hand-over is acceptable **as an interim measure**: it fixes trust establishment
(F1) without weakening anything, and leaves after-pairing transport security exactly as it is
today. It must not be described as secure transport. Reviewers must confirm this (§12).

## 6. State machines

### 6.1 Mac offer lifecycle (one active offer per Mac, in memory only)

| State | Entered when | Leaves to |
|---|---|---|
| IDLE | — | SHOWING when the user clicks "Pair new phone" and the RNG succeeded |
| SHOWING(pid, ps, createdAt, badBinders = 0) | QR shown | LOCKED on the first M1 passing §6.3; INVALID on expiry, Cancel, window closed, 5 bad binders, system sleep, screen sleep, screen lock, app quit |
| LOCKED | atomically with that M1 (main queue) | PAIRED or FAILED |
| PAIRED / FAILED / INVALID | terminal; `ps`, keys and transcript erased | IDLE; a new code needs "New code" |

**Single use.** The QR becomes invalid at LOCKED, whatever the outcome. "New code" while SHOWING
invalidates the old offer first. Offers are never persisted, so an app restart invalidates them.

**Sleep-aware expiry (M6).** `createdAt` is taken from a clock that keeps counting while the
system sleeps — `ContinuousClock` (Swift, macOS 13+; documented to advance during sleep) or
`mach_continuous_time`. On every M1 the Mac checks `now − createdAt ≤ 120 s` with that clock,
independent of any UI timer. The countdown timer may use any clock; it is cosmetic. In addition
the offer becomes INVALID on `NSWorkspace.willSleepNotification` and
`screensDidSleepNotification` (already observed for diagnostics, `Pairing.swift:2271–2275`) and
on screen lock (the distributed notification `com.apple.screenIsLocked`, **behaviour on the target
macOS versions to be verified**, OQ-13). That `DispatchTime`-based timers pause during sleep is
an assumption from platform documentation, not verified in this repository; the design does not
depend on it.

### 6.2 Mac session states for a QR handshake

| State | Accepts (in addition: nothing else) | Next | Timeout (sleep-aware) |
|---|---|---|---|
| FRESH (incoming socket, mode `none`) | M1 → §6.3; legacy `pairing.offer` → §8.2 | QR_AWAIT_PHONE_AUTH after sending M2 and M3 | existing 8 s connection timer, **cancelled** when M1 passes §6.3 (M4) |
| QR_AWAIT_PHONE_AUTH | M4 | QR_AWAIT_USER | 15 s from M1 |
| QR_AWAIT_USER | nothing (any message from the phone fails) | QR_AWAIT_DONE after Accept (send M5); FAILED on Decline (`reject: declined`) | 120 s → `reject: failed` |
| QR_AWAIT_DONE | M6 | PAIRED: pin (§6.4), identify (§7.2), connected | 15 s |

QR session timers replace the session's generic `timeoutWork` (M4); the existing 8 s
`scheduleConnectionTimeout` (`Pairing.swift:3647–3675`) and 120 s `verificationTimeout` of the
legacy flow do not apply to a session in mode `qr`. Any message outside its state, a duplicate,
any non-`qrpair` message before PAIRED, or a closed socket → FAILED: erase secrets, close, offer
INVALID (if LOCKED), error shown. No retries inside a handshake.

### 6.3 Mac validation order for M1 (L7) and errors

1. Session is in mode `none`, incoming, no deviceId, no pairing key (§7.1); otherwise close.
2. JSON parse; exact keys; `v = 1`; sizes; canonical base64; `hsid` is a lowercase UUID. Else
   `reject: failed`, close, **not counted**.
3. An offer exists in SHOWING and is not expired (§6.1). Else `reject: expired_or_unknown`.
4. `pid` equals the offer's `pid` (constant time). Else `reject: expired_or_unknown`, **not
   counted** (before any M1 the `pid` is known only from the QR).
5. `eP` passes point validation (§5.2). Else `reject: failed`, not counted.
6. Binder verifies (constant time). Else `reject: failed`, `badBinders += 1`; at 5 the offer
   becomes INVALID ("Pairing code was used incorrectly — create a new one").
7. Offer SHOWING → LOCKED (atomic; the Mac processes messages serially on the main queue,
   `Pairing.swift:2296`, `4336`), session mode → `qr`, generic timer cancelled.
8. Generate `eM`, `nM`; derive keys; send M2 and M3.

Offer already LOCKED at step 3: `reject: busy`. No state is changed and no key is generated
before step 7.

### 6.4 Pinning and identity rules (L1)

- **Phone:** on a verified M5 it writes the pin `(Mac deviceId string, IK_M, macName)`
  **synchronously** and checks the result; only on success it sends M6. On failure: "Could not
  save the pairing", close. (`apply()`-style asynchronous writes, as in `DeviceCore.kt:107–111`,
  are not acceptable for this write.)
- **Mac:** on a verified M6 it writes the pin through `DeviceRegistry.remember` (which refuses to
  rebind a deviceId to another key, `DeviceCore.swift:121–124`) and checks the returned value;
  only on success it identifies and marks the session connected. On failure: FAILED, close, error.
  Writing through `MacTrustRegistry.remember` directly is not allowed, because it overwrites a
  different key (`MacTrustRegistry.swift:47–53`). Today's `saveTrust` ignores the result
  (`Pairing.swift:4255–4257`); the QR path must not reuse it unchanged.
- **Atomic mismatch check.** The identity-mismatch check runs again **at the moment of writing**
  (not only when M4 arrives), because up to 120 s pass between M4 and M6.
- **Same key, already pinned:** allowed; the record's name and time are updated. This is the
  recovery for a lost M6 and for one-sided Forget.
- **Different key for a pinned deviceId, outside QR:** never accepted. A legacy reconnect with
  another key is blocked and listed (decision C); nothing is offered except Forget.
- **Different key for a pinned deviceId, inside QR (QR recovery):** the only way a pin is replaced.
  It is allowed because the user started this QR session locally (Mac: "Pair new phone"; phone:
  "Scan pairing code") and scanning proves presence at the Mac's screen; a peer cannot start, reach
  or resume a QR session (§6.1, §7.1). Rules:
  - The phone replaces its pin for `mid` only after M3 verified (`mfp` from the QR, `SIG_M`, `FIN_M`)
    and its user confirmed a screen that names the Mac and says its saved key will be replaced, with
    the check code.
  - The Mac replaces its pin for the phone's deviceId only after M6 and its user's Accept on a prompt
    that names the phone, says its saved key will be replaced, and shows the check code.
  - Each replacement is bound to that QR session (`hsid`, `pid`); no flag outlives it, and a
    cancelled, expired or failed session leaves every pin unchanged.
  - A key mismatch on a legacy reconnect never offers QR, and nothing received over the network
    starts a QR offer.
- **M6 lost:** the phone has pinned, the Mac has not. Recovery: pair again (same key → allowed).
  Until then the phone's legacy reconnect to that Mac is refused by §8.2, and the phone shows
  "<Mac> no longer trusts this phone — pair again".
- Nothing is written before these points; any earlier failure leaves both trust stores unchanged.

### 6.5 Android states

| State | Event | Next |
|---|---|---|
| IDLE | "Scan pairing code" | PERMISSION (if needed) → SCANNING |
| SCANNING | valid QR (§3.2) | RESOLVING; invalid: message, keep scanning |
| RESOLVING | `_bridgey._tcp.` with TXT `id` matching `mid` by UUID value | CONNECTING; 15 s: "Mac not found on this network" |
| CONNECTING | TCP up (outgoing dial, mode `qr` set before sending) | send M1 → AWAIT_RESP |
| AWAIT_RESP | M2 | AWAIT_MAC_AUTH; `reject`: its message; closed without reply: "Update Bridgey on your Mac or try again" (an old Mac closes the socket after its 8 s timer, L11) |
| AWAIT_MAC_AUTH | M3 verified | send M4, show check code → AWAIT_DONE |
| AWAIT_DONE | M5 verified | pin (§6.4), send M6, identify (§7.2), PAIRED; `reject: declined`: "Pairing was declined on the Mac" |
| any | Cancel (close socket), unexpected message, socket closed, 15 s per step, 130 s in AWAIT_DONE (elapsed-realtime clock, counts deep sleep) | FAILED: erase secrets, close |

One QR handshake at a time on the phone; a new scan cancels the previous one. App restart loses
in-memory state; the other side sees a closed socket and fails.

## 7. Integration with the existing code

### 7.1 Session mode and roles (M3)

Every TCP session gets a mode, fixed by its first handshake message and **never changed**:

| Mode | Set when | Allowed handshake messages afterwards |
|---|---|---|
| `none` | session created | the one message that sets the mode |
| `legacy` | Mac or phone receives or sends `pairing.offer` / `pairing.answer` for a **trusted** deviceId | only `pairing.*` per today's `HandshakeGate`; every `qrpair.*` → close |
| `qr` | Mac: M1 passes §6.3 step 7. Phone: before it sends M1 on its QR dial | only the `qrpair.*` message expected in the current state; every `pairing.*` → close |

Role rules (enforced in the gate, not in the UI):

| Message | Accepted by | Never accepted by |
|---|---|---|
| `qrpair.init` | Mac, incoming session, mode `none` | any phone; any session the Mac dialled |
| `qrpair.resp`, `qrpair.mac_auth`, `qrpair.done` (M5), `qrpair.reject` | phone, on its own QR dial, mode `qr` | any Mac; any phone session it did not dial for QR |
| `qrpair.phone_auth`, `qrpair.done` (M6) | Mac, mode `qr`, in the matching state | any phone |

The gate's inputs grow from `(kind, phase, initiatedLocally, hasPairingKey, remoteConfirmed,
sessionMatches)` to also include `mode`, `qrState` and `platformRole` (mac/phone). A naive port
of the Mac rules to Android would accept `qrpair.init`; the table above forbids it.

### 7.2 Identification and existing sessions (M4)

- A QR session stays **unidentified** (not in `PeerSessionManager.entries`) until PAIRED. While
  in mode `qr` it is excluded from the generic pending timeout and from `identify()`.
- At PAIRED, after the pin write succeeded, the session is identified with a dedicated call
  (e.g. `identifyAfterQrPairing(session, deviceId)`) that, unlike `identify()`, **replaces** an
  existing session of the same deviceId: the old session (legacy reconnect, possibly connected)
  is ended without reconnect, and the QR session becomes the connected one. This is safe because
  the QR session's peer has just been authenticated by `SIG_*` against the key now pinned.
  Today's `identify()` would return `.rejectedDuplicate` for a connected deviceId
  (`DeviceCore.swift:220–227`); that rule stays unchanged for every other path.
- Re-pairing a currently connected phone (same key) is therefore allowed and ends in exactly one
  connected session.

### 7.3 Connection limits (M1, M2)

- **Mac (new):** at most 16 unidentified incoming sessions in mode `none` (today unlimited,
  `DeviceCore.swift:203–206`, `Pairing.swift:2329–2340`). When full, a new incoming connection
  evicts the **oldest** session in mode `none` (not one in mode `qr` or `legacy`). Sessions in
  mode `qr` are limited to one (the one that locked the offer). An attacker can churn the 16
  slots, but a legitimate phone's M1 follows its TCP connect within one round trip and moves the
  session to `qr` immediately.
- **Android (changed):** incoming and outgoing pending sessions get separate limits (today one
  shared limit of 16, `PairingCoordinator.kt:2049`): incoming mode-`none` sessions ≤ 16 with the
  same oldest-first eviction; outgoing dials ≤ 8, never displaced by incoming ones; the QR dial is
  outgoing and always has a slot.
- These limits are part of the QR change (or a direct prerequisite).

### 7.4 Other integration rules

- **Legacy `pairing.answer` binding (L10):** a legacy `pairing.answer` must carry the deviceId
  the session expected (`expectedDeviceID` on the Mac, `expectedDeviceId` on Android); otherwise
  close. Today it is not checked (`Pairing.swift:2673–2685`, `PairingCoordinator.kt:2470–2481`).
- **BLE** is untouched; it never performs a new pairing (`BleTransport.kt:200–202`,
  `BleTransport.swift:23`), and QR-created pins have the existing format.
- **Diagnostics (L5):** record `qr_offer created / locked / paired / failed(reason)` and
  `session origin = qr`; never `pid`, `ps`, `hsid`-derived values beyond today's session
  pseudonym, keys, MACs, the check code or the URI. QR paths must not log host or port (today's
  `CONNECT attempting %@:%d` lines, `Pairing.swift:706`, `3624`, are outside this change).

## 8. Compatibility and downgrade

### 8.1 Existing trusted devices

Pins are unchanged. Existing pairs — phone↔Mac and Mac↔Mac — keep reconnecting through the
legacy reconnect handshake (mode `legacy`). Pins created by the old six-digit pairing could in
theory have been created under F1; nothing proves that they were. No forced re-pairing, and no
re-verification action: an existing pin is replaced only by QR recovery after a genuine identity
loss (decision C, §6.4).

### 8.2 Downgrade and Mac↔Mac (H1, decision A)

Disabling the old UI is not enough. In QR-capable builds, **in the protocol handlers**:

1. A legacy `pairing.offer` or `pairing.answer` whose `deviceId` has no pin is rejected and the
   session closed — **before** `identify()`, before generating an ephemeral key and before
   sending an answer. No verification prompt for legacy pairing exists any more.
2. The Mac's `pair()`/`dial()` to a peer without a pin is removed (`Pairing.swift:675–729`
   today can dial any discovered peer). A Mac dials only trusted peers (reconnect).
3. There is **no exception** by platform, device type or any mDNS value. A peer that claims to be
   a Mac gets exactly the same treatment.
4. A trusted deviceId may still use legacy reconnect; it must sign with the pinned key, so the
   exception cannot create a new pairing.
5. A Mac never sends `qrpair.init` and never accepts `qrpair.resp`, `mac_auth` or M5 (§7.1), so
   two Macs cannot run QR Pairing with each other either.

Consequences: no new Mac↔Mac pairing in QR builds; existing Mac↔Mac pairs keep working; a
QR-capable device cannot newly pair with an old build (the work Mac on `29b7c98a` must be updated
before a new pairing; its existing pairs keep working). An old Mac drops `qrpair.*` on a pending
session in its routing guard (`Pairing.swift:2627–2637`) and closes it after its 8 s timer, so
the phone reports "Update Bridgey on your Mac or try again" (L11).

### 8.3 Telling QR messages from legacy ones

By `kind` (`qrpair.*` vs `pairing.*`), enforced by the session mode (§7.1), and by the QR version
`v`. No other wire change or version negotiation is needed: in QR builds a new pairing has no
legacy fallback. A future QR v2 uses a new `v` and new labels.

### 8.4 What QR pairing does not fix

See §13. F3–F6, F7, F11, F16 and N6 remain. QR pairing fixes how trust is **established**, not
how it is used afterwards.

## 9. Threat model

Attackers: A1 active LAN attacker (read, inject, drop, reorder, spoof mDNS), passive observer,
A2 radio-range BLE device, A3 someone who sees or photographs the screen, A4 a paired peer that
turns malicious.

Assumptions: (a) the user scans the QR on the screen of the Mac they intend to pair; (b) the
Mac's identity private key has not been extracted; (c) P-256 ECDH, ECDSA, HKDF-SHA-256,
HMAC-SHA-256 and AES-256-GCM are secure as implemented by the platform; (d) the QR is seen by
nobody else within its lifetime, unless stated.

| # | Threat | Result | Why |
|---|---|---|---|
| 9.1 | A1 impersonates the Mac (mDNS answer for `mid`, intercepted connection) | **Prevented** under (a)–(c) | Phone requires `SHA-256(IK_M) = mfp` and `SIG_M` over the transcript; without `SK_M` no valid M3 exists, even with `ps` |
| 9.2 | A1 impersonates the phone or splices two sessions | **Prevented** under (b)–(d) | M1 needs the binder (`ps`); M4 needs `FIN_P` keyed from `HS` (`ps` and `Z`); swapping `eP`/`eM` changes `TH2` and breaks `SIG_M`, `FIN_*` |
| 9.3 | Passive observer during pairing | **Prevented** for the session key and signatures; identities only **limited** (L6) | Keys need `Z`. M3/M4 hide identity keys during pairing, but mDNS TXT `id` (`Discovery.swift:136`) and plaintext `identityKey` in every legacy `pairing.confirm` reveal them anyway |
| 9.4 | Replay of M1 or a later message | **Prevented** | Offer locks on the first valid M1; later messages are bound to fresh `eP`, `eM`, `nP`, `nM`, `hsid` via the transcript; another offer has another `ps`/`pid` |
| 9.5 | A3 photographs the QR and races the real phone | **Limited** | First valid M1 locks the offer. 120 s real-time lifetime, invalid on sleep/lock, single use; the Mac's prompt shows the phone's name **and the check code**, which the user compares with the phone in hand (§5.5); the real phone gets `busy` and says "This code was already used — choose Decline on the Mac" |
| 9.6 | Screen capture, recording or sharing of the QR (OQ-10) | **Not prevented**, limited only by lifetime and single use | `NSWindow.sharingType = .none` gives no protection: Apple documents it as "A legacy constant that macOS no longer uses … Don't use this value to hide or omit content from being captured" ([Apple](https://developer.apple.com/tutorials/data/documentation/appkit/nswindow/sharingtype-swift.enum/none.md)); ScreenCaptureKit ignores it on macOS 15+ ([report](https://github.com/tauri-apps/tauri/issues/14200)). The design does not use it as a security boundary. The QR window offers no copy, save or share |
| 9.7 | A1 DoS against pairing | **Limited** | Unknown `pid`, malformed M1: cheap reject, offer untouched; bad binders need the real `pid` (QR only); connection caps with oldest-first eviction (§7.3); 15 s handshake steps. A1 can always cut TCP |
| 9.8 | Secrets in logs, diagnostics, crash reports, clipboard | **Limited by rule** | `ps`, `pid`, the URI, the QR image, ephemeral private keys, `ES`/`HS`/`MS`, derived keys, MACs and the check code are never logged, exported or copied; only state names and short reasons. The scanner library must not log decoded text (OQ-11). Zeroization is best effort |
| 9.9 | User scans an attacker's QR | **Out of scope** | The in-app scanner is the only entry point (no `bridgey://` intent filter in `AndroidManifest.xml`); the phone shows the Mac's authenticated name |
| 9.10 | Compromised paired device (A4) | **Out of scope** | Revocation is Forget |
| 9.11 | Compromised Mac identity key | **Out of scope** | With `SK_M` and the QR an attacker can impersonate the Mac; with `SK_M` alone it lacks `ps` |
| 9.12 | Downgrade to six-digit pairing, including via Mac↔Mac or a claimed platform | **Prevented** in QR builds | §8.2: no legacy new pairing, no exceptions |
| 9.13 | Forward secrecy of the session key | **Provided** | Ephemeral ECDH; a later leak of `ps` or identity keys does not reveal recorded sessions |
| 9.14 | Weak randomness | **Prevented by rule** | RNG failure aborts (§3.2) |

## 10. UX and scanner requirements

### 10.1 Android QR library (checked 2026-10-29/30)

| Option | Licence / maintenance | Fit | Verdict |
|---|---|---|---|
| zxing-cpp Android wrapper `io.github.zxing-cpp:android:3.1.1` | Apache-2.0, active ([repo](https://github.com/zxing-cpp/zxing-cpp)) | Tag `v3.1.1` declares `androidCompileSdk = 36`, `androidMinSdk = 21`, CameraX 1.5.2 ([version catalog @ v3.1.1](https://raw.githubusercontent.com/zxing-cpp/zxing-cpp/v3.1.1/wrappers/android/gradle/libs.versions.toml)) — matches this project (`compileSdk 36`, `minSdk 26`). Native code per ABI | **Recommended.** Still to check: AAR metadata, native size per ABI, no logging of decoded text (OQ-11) |
| ZXing core (Java) + own CameraX analyzer | Apache-2.0, maintenance mode ([repo](https://github.com/zxing/zxing)) | Pure Java | Fallback |
| zxing-android-embedded | Last release 4.3.0, zxing core 3.4.1 ([releases](https://github.com/journeyapps/zxing-android-embedded/releases)) | Old | Not recommended |
| ML Kit bundled `com.google.mlkit:barcode-scanning:17.3.0` | Proprietary | No Play services needed for the bundled model ([docs](https://developers.google.com/ml-kit/vision/barcode-scanning/android)), but ML Kit "send[s] metrics about the performance and utilization of the APIs" to Google ([terms](https://developers.google.com/ml-kit/terms)) | **Rejected** (conflicts with "no telemetry", `SECURITY.md`) |

### 10.2 Android camera and permission

- Add `CAMERA` and `<uses-feature android:name="android.hardware.camera" android:required="false"/>`.
- Ask only when the user taps "Scan pairing code", with a one-line reason.
- Denied: explain, offer "Open settings", never block other features, no weaker fallback.
- Frames analysed in memory only, never saved; decoded text never logged.
- New OS permission and dependency ⇒ security-reviewer review (project rule).

### 10.3 Flows and messages

| Situation | Mac | Phone |
|---|---|---|
| Start | "Pair new phone" → QR window: QR, countdown, "New code", Cancel | "Scan pairing code" → camera |
| Handshake running | "Connecting to a phone…" | "Connecting…" |
| Mac verified, waiting | "<phone name> wants to pair. Check code: 123 456" — Accept / Decline | "Check code: 123 456 — confirm on your Mac" + Cancel |
| Success | "Paired with <phone>" | "Paired with <Mac name>" |
| Expired, slept or locked | "Code expired" + "New code" | "This code has expired. Create a new one on the Mac." |
| Used by someone else | (prompt shows a phone the user does not hold) | "This code was already used — choose Decline on the Mac and create a new code." |
| Wrong Mac | — | "This is not the Mac you scanned." |
| Mac not found | — | "Mac not found. Make sure both are on the same Wi-Fi." |
| Old Mac build | — | "Update Bridgey on your Mac or try again." |
| Declined / cancelled | "Pairing cancelled" | "Pairing was declined on the Mac" |
| Key mismatch on reconnect | Device listed as "Blocked · its security key changed"; only Forget | same |
| QR recovery (pinned deviceId, new key) | Accept prompt: "<phone> — its saved key will be replaced. Check code: 123 456" | "<Mac> — its saved key will be replaced. Check code: 123 456" + confirm |
| This device lost its own key | Recovery card: Reset Identity (new key, all pairings removed) | same |
| Save failed | "Could not save the pairing" | same |
| Another Mac tries to pair | not offered (decision A) | — |

The check code is labelled "Check code", never "Pairing code", and is shown only next to the
Accept decision.

### 10.4 Mac QR display

`CIQRCodeGenerator` (verified on this Mac), message = the URI as ASCII, correction M,
nearest-neighbour scaling, quiet zone of 4 modules, own window or sheet. **No reliance on
`NSWindow.sharingType` (§9.6).** No copy, drag, save or share of the image or URI.

### 10.5 Small UX proposal: Forget on the Mac (separate change)

Today "Forget device" sits at the end of the feature toggles inside a collapsed row in Settings ›
Paired devices (`BridgeyApp.swift:855`). Proposal: a visible "Forget…" action on each row and in
its context menu, with a confirmation naming the device and saying it must be paired again with a
new QR code. After a one-sided Forget, the other side's reconnect is refused by §8.2; that side
cannot tell why (the refusal is a plain close), so it shows the device as offline rather than
claiming it "no longer trusts" it (review 2 N12).

## 11. Test plan

### 11.1 Shared vectors (Swift and Kotlin produce identical bytes)

Fixed `ps`, `pid`, `hsid`, `mid`, `mfp`, both ephemeral private keys, `nP`, `nM`, test identity
keys and names → expected `CTX`, every `T_x`, `ES`, `binder_key`, `binder`, `Z`, `HS`, `TH2`,
handshake secrets, keys, IVs, finished keys, sealed M3/M4, `TH4`, `MS`, `DONE_*`, `check`,
`session_key`, `session_id`. ECDSA is randomized: signatures are verified, and fixed test
signatures are injected where transcript bytes depend on them. One shared JSON vector file.
Vectors exist and pass on both platforms **before** any network integration.

### 11.2 Negative tests (fail closed, nothing pinned, offer as stated)

| Test | Expected |
|---|---|
| M1 wrong binder | `reject: failed`, `badBinders` +1, no M2, no key generated |
| 5 wrong binders | offer INVALID |
| M1 unknown `pid`, malformed fields, non-canonical base64, off-curve or infinity `eP` | `reject`, offer unchanged, not counted |
| M1 after expiry, after sleep, after screen lock, after Cancel | `reject: expired_or_unknown` |
| QR shown, Mac slept 5 min, then M1 | `reject: expired_or_unknown` (sleep-aware clock) |
| Two phones, same QR | first locks, second `reject: busy` |
| Replayed M1 | `busy` while LOCKED, `expired_or_unknown` after |
| M3: wrong `mid`, wrong key for `mfp`, bad `SIG_M`/`FIN_M`, tampered ciphertext, wrong AAD | phone aborts, nothing pinned |
| Signature valid over another transcript | fails |
| M4: bad `SIG_P`/`FIN_P`, own deviceId, platform ≠ android | Mac FAILED, nothing pinned |
| Pinned deviceId, different key (at M4 and changed between M4 and M6) | identity-changed error, nothing rebound |
| Pinned deviceId, same key, phone currently connected | re-pair succeeds; old session ended; exactly one connected session |
| Pin write fails (simulated) | no M6 (phone) / not connected (Mac), error shown |
| RNG failure (simulated) | no offer / no handshake |
| Out of order, duplicate, extra items or keys | FAILED |
| Injected `pairing.offer` / `pairing.answer` into a `qr` session | close (mode rule) |
| `qrpair.*` into a `legacy` session | close |
| `qrpair.init` to the phone; `qrpair.resp` to the Mac | close (role rule) |
| Legacy `pairing.offer` from an untrusted deviceId, claiming any platform | closed before identify, no key generated, no prompt |
| Legacy `pairing.answer` with a deviceId ≠ expected | close |
| Mac `pair()` to an untrusted peer | not possible (API removed) |
| Legacy reconnect phone↔Mac and Mac↔Mac (trusted) | works unchanged |
| M6 lost | phone pinned, Mac not; re-pair with the same key succeeds |
| Decline | `reject: declined`, nothing pinned |
| Timeouts in every state | FAILED at the stated time; QR session not closed by the 8 s generic timer |
| 16 idle incoming sockets on the Mac, then a phone scans | oldest evicted, QR handshake completes |
| 16 idle incoming sockets on Android, then a QR dial | dial proceeds (separate outgoing limit) |
| Old Mac build | phone shows "Update Bridgey on your Mac or try again" after the close |
| Secrets in logs and diagnostic exports | grep finds no `ps`, `pid`, URI, check code |

### 11.3 Parser fuzzing

QR string grammar and TLV/record parser: random, mutated, maximum, oversized, truncated inputs →
no crash, reject.

### 11.4 Integration and hardware

Loopback harness with a proxy that drops, replays, reorders and rewrites `qrpair.*` messages and
injects legacy messages: every case fails closed. Hardware regression: reconnect after Wi-Fi
off/on, Media Continuity over TCP and BLE, existing phone↔Mac and Mac↔Mac pins reconnect, QR pair
S23 ↔ M4, scan in poor light and at an angle, camera denied, Mac sleep and screen lock with the
QR open, two phones on one code.

## 12. Open questions and checklist for the next review

### 12.1 Open questions

| # | Question | Status |
|---|---|---|
| OQ-1 | Is the PSK-plus-signature composition sound as specified, or should it follow RFC 8773bis or a Noise pattern literally? | Open — human cryptographer |
| OQ-2 | Is the binder over `CTX ‖ T_1'` a faithful analogue of the TLS ext binder? | Review 1: same structure, label differs; human confirmation open |
| OQ-3 | One GCM record per direction with nonce = IV (D2)? | Review 1: no objection; human confirmation open |
| OQ-4 | Export into the v1 session key (D3) | Decided (B); acceptability argued in §5.6; reviewer and human confirmation open |
| OQ-5 | Phone consent: scan plus check code, no extra tap | Decided as written |
| OQ-6 | EC point validation | **Requirement** (§5.2); CryptoKit behaviour to be proven by a negative test |
| OQ-7 | 5 bad binders per offer, 120 s lifetime | Default kept |
| OQ-8 | Mac pending-session cap | Resolved in §7.3 |
| OQ-9 | Endpoint hint for networks without mDNS | Not in v1 |
| OQ-10 | `NSWindow.sharingType` | Resolved: no protection, not used (§9.6) |
| OQ-11 | zxing-cpp 3.1.1 | `compileSdk 36` verified; native size per ABI and logging behaviour still to check |
| OQ-12 | Secure Enclave for the Mac identity | Implemented for new identities (`9d15faa`); existing identities stay software; `mfp` is the same X9.63 hash for both |
| OQ-13 | `com.apple.screenIsLocked` delivery on the target macOS versions | Open — verify on hardware |
| OQ-14 | Does `ContinuousClock` advance during sleep on the target macOS versions as documented? | Open — verify on hardware (test in §11.2) |

### 12.2 Checklist for security review 2

- [ ] Key schedule (§5.1–5.2): every secret derived once, labels distinct, `ps` and `Z` both
      required for handshake, finished, done, check and session keys.
- [ ] Binder and validation order (§5.3, §6.3): nothing locked, generated or sent (except
      `reject`) before step 7; unknown `pid` and malformed input not counted.
- [ ] Transcript (§4.2): canonical; `hsid` bound in `CTX`; every field is in the transcript or is
      its MAC.
- [ ] Signatures, Finished, Done (§5.4): contexts distinct; order correct; no unknown-key share.
- [ ] Check code (§5.5): cannot weaken MITM protection; not confusable with the old code.
- [ ] Hand-over to v1 (§5.6): key independence holds; no claim of secure transport remains.
- [ ] Session mode and roles (§7.1): no `pairing.*` inside `qr`, no `qrpair.*` inside `legacy`,
      Android never accepts `qrpair.init`, Mac never accepts phone-side messages.
- [ ] Identification (§7.2): QR session cannot displace another device; replacement only for the
      same deviceId after a successful pin.
- [ ] Downgrade and Mac↔Mac (§8.2): no exception by platform or mDNS; check happens before
      `identify()` and key generation; Mac dial to untrusted peers removed.
- [ ] Pinning (§6.4): synchronous write with checked result, atomic mismatch check,
      `DeviceRegistry` path only.
- [ ] Limits (§7.3): Mac cap and eviction; Android separate in/out limits.
- [ ] Expiry (§6.1): sleep-aware clock; invalidation on sleep, screen sleep, lock.
- [ ] Secrets and RNG (§3.2, §9.8): RNG failure aborts; nothing secret in logs or diagnostics;
      no pid-derived pseudonym.
- [ ] Residual risks (§13) stated, not hidden; roadmap (§14) present.

## 13. Residual risks (accepted for QR Pairing v1)

| Risk | Origin | Why it remains | Who can exploit it | Planned fix |
|---|---|---|---|---|
| **F3** replay inside a session: a captured ciphertext can be re-sent with a new plaintext `messageId` | v1 record layer: `messageId` outside AEAD, 256-entry plaintext id cache (`Pairing.swift:4377–4381`) | Decision B | A1 on-path | Record layer v2 (§14) |
| **F4** reflection: one key for both directions | v1 `encrypt()` (`ProtocolCrypto.swift:51–57`) | Decision B | A1 on-path | Record layer v2 |
| **F5** unauthenticated metadata and plaintext control messages (`kind`, `files.cancel`, acks) | v1 framing | Decision B | A1 on-path | Record layer v2 |
| F6 input replay on the input channel | input framing | Out of scope | A1 on-path | Record layer v2 |
| F7 BLE identity disclosure | BLE handshake | Out of scope | A2 | BLE handshake v2 |
| A3 race with a photographed or captured QR | optical channel | Only limited (lifetime, single use, check code, Decline) | someone who sees the screen within 120 s and is on the LAN | — (inherent) |
| Screen capture of the QR | macOS offers no capture exclusion for normal windows | §9.6 | local malware or screen sharing | — |
| Random-nonce limit of the v1 key (~2^32 records) | v1 record layer | Far above real sessions | — | Record layer v2 (counter nonces) |
| Pins from the old six-digit pairing might stem from F1 | history | No evidence; forced re-pairing not justified | — | — (QR replaces a pin only in recovery, decision C) |
| No new Mac↔Mac pairing | decision A | Feature gap, not a vulnerability | — | future Mac↔Mac pairing design |

QR Pairing v1 must not be presented as making Bridgey's communication secure against an active
network attacker. It makes **pairing** resistant to MITM and grinding.

## 14. Roadmap items created by this specification

1. **Record layer v2** (new): per-direction keys and IVs, counter nonces, header as AAD, all
   application fields encrypted, one format for TCP, input/video and BLE, channel-instance
   binding to avoid nonce reuse on channel reopen (Security v2 §5 and its review notes). Fixes
   F3–F6. Needs its own specification, review and human cryptographic review.
2. **Documentation:** update `docs/protocol.md` (pairing section still describes nonces and a
   six-digit code that the code does not implement, `protocol.md:112–118`) and `SECURITY.md`
   (target design still names the six-digit code) together with the QR implementation.
3. **Legacy hardening:** explicit point validation on the legacy path; `pairing.answer` bound to
   the expected deviceId (§7.4) if not done with QR.
4. **Mac↔Mac pairing** design, if the feature is wanted again.
5. **Authenticated rotation** (F11): a rotation signed by the old key would let a device move to a
   new key without recovery; the Secure Enclave part is implemented (`9d15faa`).
6. **Human cryptographic review** of this specification before any release beyond the developer's
   own devices.

## 15. Security review 1 findings and their status

Review 1: security-reviewer agent, 2026-10-30, verdict APPROVE WITH CONDITIONS. Findings are kept
as reported; status as of revision 2.

| # | Finding (review 1) | Status | Change in revision 2 |
|---|---|---|---|
| H1 | Mac↔Mac new pairing not addressed; any platform exception would reopen F1 | **Resolved** | Decision A; §0, §8.2 (no exception, check before identify/key generation, Mac dial to untrusted peers removed), role rules §7.1, test §11.2 |
| H2 | Session after pairing inherits F3–F5 | **Accepted risk** | Decision B; §5.6 evaluation, §13 residual risks, §14 roadmap item 1, wording in §1 |
| M1 | No pending-session cap on the Mac | **Resolved (spec)** | §7.3: 16 mode-`none` sessions, oldest-first eviction, one `qr` session |
| M2 | Android cap of 16 shared by incoming and outgoing | **Resolved (spec)** | §7.3: separate limits, QR dial always has a slot |
| M3 | Gate allows legacy `pairing.offer` inside a QR handshake; roles not explicit | **Resolved** | §7.1 session mode `none/legacy/qr`, fixed by the first message; role table |
| M4 | `identify()` and timers not integrated; re-pair of a connected phone | **Resolved (spec)** | §6.2 timers replace generic ones; §7.2 identification at PAIRED with same-deviceId replacement |
| M5 | Accept prompt shows only an attacker-chosen name | **Mitigated** | Check code on both screens (§5.5, §10.3), clear `busy` message (§9.5) |
| M6 | 120 s expiry across Mac sleep | **Resolved (spec), verification open** | Sleep-aware clock check on M1, invalidation on sleep/screen sleep/lock (§6.1); OQ-13, OQ-14 |
| L1 | Pin write result ignored; async write; mismatch check only at M4 | **Resolved (spec)** | §6.4 synchronous checked write via `DeviceRegistry`, atomic recheck |
| L2 | `SecRandomCopyBytes` result not checked | **Resolved (spec)** | §3.2 abort on failure |
| L3 | deviceId and key string canonical forms | **Resolved** | §4.3: pins keyed by the exact authenticated deviceId string; `ID_*` carry 36-char strings |
| L4 | Android point validation missing | **Resolved (requirement)** | §5.2 explicit check required; CryptoKit by negative test |
| L5 | `hex(pid)` as session id leaks a pid tag into diagnostics | **Resolved** | §4.1 random `hsid`; §7.4 diagnostics rules |
| L6 | §9.3 overstated identity confidentiality | **Resolved** | §9.3 rewritten |
| L7 | M1 validation order undefined | **Resolved** | §6.3 |
| L8 | URI parsing via a URI library could percent-decode | **Resolved** | §3.2 exact raw grammar |
| L9 | Switch from handshake id to session id undefined | **Resolved** | §4.1 switch point |
| L10 | Legacy `pairing.answer` not bound to the expected deviceId | **Resolved (spec)** | §7.4 |
| L11 | Old Mac closes after ~8 s, not 15 s | **Resolved** | §6.5, §8.2 message mapping |
| L12 | Unauthenticated `reject`, close as Cancel | **Accepted** | Unchanged; reasoning in §4.3 |
| L13 | Random-nonce limit under one key | **Accepted risk** | §5.6, §13, roadmap §14.1 |
| OQ-6 | Point validation | **Resolved (requirement)** | §5.2 |
| OQ-10 | `NSWindow.sharingType` | **Resolved** | §9.6, §10.4 — not relied upon |
| OQ-11 | zxing-cpp vs `compileSdk 36` | **Partly resolved** | Verified compatible; size and logging open |
| Doc | `Discovery.swift:69` cited for TXT `id` | **Resolved** | §3.1 cites `:136` |
| Doc | "old builds ignore via default branch" imprecise | **Resolved** | §8.2 cites the routing guard |

"Resolved (spec)" means the specification now requires it; the implementation and its tests must
show it.

### 15.1 Security review 2 findings (2026-10-30), recorded in revision 3

Review 2 (security-reviewer agent): APPROVE WITH CONDITIONS, no blocker for the v1 hand-over. The
findings are recorded here for the first time; all are **open** and must be met by the
implementation and its tests (security review 3 follows).

| # | Severity | Finding | Required by the implementation |
|---|---|---|---|
| N1 | Medium | A legacy completion can still **create** a pin (Android: `forget()` clears the registry before it ends the session, so a confirm in between pins any key) | In QR builds a legacy path only refreshes a pin (`evaluate == trusted` at confirm and at completion, atomically with Forget on Android); test "Forget during a legacy reconnect" |
| N2 | Medium | Android integration missing: the 30 s generic watchdog kills a QR session waiting for Accept; `identify()` refuses re-pairing a connected Mac | Android counterparts of §6.2/§7.2; pin API with `commit()` and the mismatch check under one lock (L1) |
| N3 | Low | `busy` is sent before `pid` is checked (reveals a pairing in progress); no close after `reject` | Compare `pid` before `busy`; close after every `reject` |
| N4 | Low | Connection churn can evict a legitimate phone from the 16 mode-`none` slots | Per-address cap (e.g. 4); evict from the source with most slots; phone precomputes `eP` and the binder before connecting |
| N5 | Low | Today's decoders accept unknown keys (`Codable`, `optString`); `true`/`1` confusion | A separate strict decoder for `qrpair.*` over the raw line |
| N6 | Low | Case-variant deviceIds: "not the Mac's own" and existing pins compared as exact strings | Compare by UUID value; refuse a QR pin when a pin with the same UUID value exists under another spelling; require lowercase in `ID_P` |
| N7 | Low | `MainActivity` is exported with `ACTION_SEND */*` | Shared text, gallery images and the clipboard never reach the QR parser |
| N8 | Low | Native image parser (zxing-cpp) parses attacker-controlled images in-process | Consider Java ZXing; pin the version and track CVEs (OQ-11) |
| N9 | Low | Sleep and screen lock invalidate only SHOWING, not the LOCKED states; timers use uptime | Sleep or lock → FAILED in LOCKED states too; QR timers on a sleep-aware clock |
| N10 | Low (unverified) | `Log.w(... it.message)` may print the whole malformed line (org.json) | No exception messages logged on the QR path |
| N11 | Low | Display names are arbitrary UTF-8 | Strip bidi and control characters; prompt says "Accept only if the phone shows the same code" |
| N12 | Info | No size limit for M4; `qrpair.done` used for M5 and M6; tag order 0x45 before 0x43; "no longer trusts this phone" promises more than the phone knows | Size limit, distinct kinds considered, text fixed (§10.5) |

## 16. Sources analysed

Code (at `189462f`): `macos/Sources/BridgeyMac/ProtocolCrypto.swift`, `Pairing.swift` (pairing
handlers, identity, listener, `accept`, timers, `saveTrust`, `Session`), `HandshakeGate.swift`,
`DeviceCore.swift`, `MacTrustRegistry.swift`, `ChannelSecurity.swift`, `Discovery.swift`,
`Reliability.swift`, `BridgeyApp.swift`, `BridgeySettings.swift`, `BleTransport.swift`,
`diagnostics/macos/RetryShadow.swift`; `android/app/src/main/java/dev/bridgey/android/PairingCoordinator.kt`,
`HandshakeGate.kt`, `DeviceCore.kt`, `BleTransport.kt`, `Reliability.kt`, `BridgeyApplication.kt`;
`platform/android/discovery/.../NsdDiscoveryService.kt`; `android/app/build.gradle.kts`,
`AndroidManifest.xml`, `android/settings.gradle.kts`, `Package.swift`.

Documents: `SECURITY.md`, `docs/protocol.md`, the Security v2 document and its review notes,
security review 1 of this specification.

External (opened 2026-10-29/30): RFC 8446 (via the Security v2 research), ML Kit barcode
scanning docs and ML Kit terms, ZXing, zxing-cpp and its version catalogs (master and `v3.1.1`),
zxing-android-embedded releases, Apple documentation for `NSWindow.SharingType.none`, a public
report on ScreenCaptureKit ignoring it. RFC 8773/8773bis and SIGMA are cited from earlier
research, not re-read. `ContinuousClock` sleep behaviour is cited from platform documentation
knowledge and is listed as OQ-14.
