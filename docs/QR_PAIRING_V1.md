# QR Pairing v1 — protocol specification (draft, revision 6)

> **Update 2026-12-25.** The handshake, key schedule and `session_key` hand-over of this specification ran on the V1 transport, which is
> removed (TLS clean cut, 2026-12-13). Pairing now runs over TLS 1.3 as `pair-v1`
> ([architecture/security/tls13/pairing-tls.md](architecture/security/tls13/pairing-tls.md), normative). What still applies from this document:
> the QR payload (§3), the identity-recovery rule and when a pin may be replaced (§6.4, §8), the single active offer and Accept step, and the
> threat discussion and residual risks (§9, §13). Sections describing the SIGMA-I messages and the V1 key schedule are history.

Status: **implemented, not approved by a human cryptographer.** Revision 6, 2026-11-09: phase 1 crypto core
(`4616e77`), phase 2 integration (`dcd4907`), legacy new pairing removed (§8.2), HW-tested S23 ↔ M4
(new pairing, refresh, replacement). AI security reviews 1–7 (all APPROVE WITH CONDITIONS, conditions
addressed in §15).

| Revision | Date | Change |
|---|---|---|
| 1 | 2026-10-29 | First draft |
| 2 | 2026-10-30 | Owner decisions A and B (§0); all findings of security review 1 addressed (§15); residual risks (§13) and roadmap (§14) added |
| 3 | 2026-11-07 | Owner decision C (§0): QR is the identity **recovery** mechanism and the only way a pin is replaced; a key mismatch outside QR is blocked and never offers anything (§6.4, §8.1, §10.3, §10.5). Security review 2 findings N1–N12 recorded (§15); they are still open and must be met by the implementation |
| 4 | 2026-11-08 | Security review 3 (§15.2): recovery only in a locally chosen `repair(target)` mode, never in mode `new` (§6.0, R3-1); compare-and-set pin replacement (§6.4, R3-2); the phone writes a replaced pin only after its user confirms after M5 (§6.4, §6.5, R3-3); N1–N12 written into §4, §6, §7 (R3-5); identity binding and marks (R3-6); write step and held sessions (§7.2, R3-7); RFC 9846 citations (§2, R3-8). UX decisions D1–D10 and owner decisions D3, D5, D6, D10 (§0, §10). Final copy (§10.3) |
| 5 | 2026-11-08 | Security review 4 (§15.3) and owner decisions E1–E4 (§0): QR repair targets only a phone pin (§6.0, A-2); same key = refresh without reset, different key = replacement with reset (§6.0 R5, §6.4, §6.5, A-3); the phone looks up pins by UUID value (§6.4, A-4); explicit range check of point coordinates on the Mac with unreduced-coordinate vectors (§5.2, OQ-6, B-1, implemented). §9.15 split into prevented and limited cases (A-1); Start Over rules and conditional hint copy (§6.4, §10.3, A-5); RFC 9973 / RFC 9257 citations (§2, A-6); FINISHING names its message, new test rows (§6.5, §11.2, A-7); `qrpair.*` lines are printable ASCII (§4.1, B-2) |
| 6 | 2026-11-08 | Security review 5 (§15.4) and owner decision E5 (§0): repair eligibility only from an authenticated platform written by a QR pin; legacy pins have no Re-pair (§6.0 R4a, Q-1). QR lookups by UUID value, legacy reconnect by string, one rule for both sides (§4.3, §6.4, Q-2); the QR session is connected at PAIRED and the Mac's `features.update` is its first v1 message (§7.2, Q-3); a refresh clears status marks (R5, Q-4); one observed `expected` value, Mac refresh row for mode `new` (§6.4, §10.3, Q-5). After HW test 1 (owner, UX review 7): **variant B** — the phone's own screen ("Click Accept on <Mac>") is the check, the check code stays as a small label; the phone's replace button is "Replace"; pairing notifications without the code (§5.5, §9.5, §10.3, OQ-5) |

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
  new pairing; with QR Pairing v1 by a `repair(target)` QR session that the user starts locally for
  that one device (§6.0). A peer can neither enter nor trigger either state, and can never create,
  select or authorize a re-pair target. The earlier six-digit re-verification
  (`9d15faa`) was removed for this reason.

- **Owner decisions of 2026-11-08 (revision 4).**
  - **D3:** Start Over on a Mac warns explicitly and names every device it removes, including
    Mac↔Mac pairs, which cannot be paired again in QR v1 (decision A).
  - **D5:** QR v1 has **no non-camera pairing path**. Users who cannot use a camera are a known
    limitation (§13). No alternative security channel is added for them; accessibility of the
    existing flow is required (§10.6).
  - **D6:** after a QR recovery the device's feature and authorization settings **reset to safe
    defaults** (§6.4).
  - **D10:** after a QR recovery the stored name of the pairing is kept.

- **Owner decisions of 2026-11-08 (revision 5, security review 4).**
  - **E1 (A-2):** a QR `repair(target)` targets only a **phone** pin. Mac↔Mac pins cannot be
    re-paired in QR v1 (decision A).
  - **E2 (A-3):** a re-pair whose peer presents the **same** key as the pin is a **refresh**: no
    replacement, no reset of settings, no replace confirmation. A **different** key is a
    **replacement** with the reset of D6.
  - **E3 (A-4):** pins are looked up by **UUID value** on both platforms, never by string.
  - **E5 (Q-1, revision 6):** repair eligibility on the Mac comes only from an **authenticated**
    platform: the `platform` item (0x45) of a verified M4, stored with the pin when QR writes it.
    The mDNS `platform` value stays a display hint. Pins without it — every pin from the six-digit
    pairing, and Mac↔Mac pins — have no Re-pair; their path is Forget, then a new QR pairing.
    The verified platform is the peer's own authenticated statement (signed in M4), not proof of
    what the device is: a device holding the pinned key could declare "android" in a QR refresh
    (review 6, Q6-11). It only narrows which rows offer Re-pair; every repair still needs the
    local user's choice and the check code (R1, 9.15b).
  - **E4 (B-1):** the Mac checks `x < p` and `y < p` explicitly instead of relying on CryptoKit,
    proven by shared vectors with unreduced coordinates.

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
| PSK plus certificate (signature) authentication together | no direct precedent: RFC 9973 (which obsoletes RFC 8773) adds certificates to an external PSK in TLS, but does not cover a PSK as the only authentication of the client (§5.2, §7); see the note below | whole handshake |
| Signing the DH shares and MACing identities with a DH-derived key | SIGMA (Krawczyk, CRYPTO 2003) | §5.4 |
| Out-of-band QR carrying a secret plus the displaying device's identity | WhatsApp companion linking (white paper v9) | §3 |

Citations: RFC 8446 is obsoleted by RFC 9846; the corresponding RFC 9846 sections are §7.1 (key
schedule), §4.3.11.2 (binder), §4.5.2 (CertificateVerify) and §4.5.3 (Finished). RFC 9846 App. F.1
states that implementations MUST NOT combine external PSKs with certificate-based authentication
unless another specification allows it; combining the QR secret with identity signatures is that
deviation, and is the core of OQ-1 for the human reviewer.

**Who authenticates whom (A-6).** The Mac authenticates with its identity signature, checked
against `mfp` from the QR. The phone has no prior credential in modes `new` and `repair`: it is
authenticated to the Mac only by knowledge of `ps` (the binder and `FIN_P`) plus the human check of
the check code, i.e. trust on first use. Its identity signature binds its key to the session; it
does not prove who the phone is. RFC 9257 §4 requires an external PSK to be known to exactly one
client and one server; a QR that someone else saw (A3) breaks that assumption, which is why the
offer locks on first use and the check code exists (§9.5, §9.15).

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
session mode and role rules of §7.1. **Strict decoding (N5)** of the raw line, normative: the line
consists only of printable ASCII (0x20–0x7E), checked on the raw bytes before parsing, so keys
compare byte for byte and no Unicode equivalence applies (B-2); one flat JSON object; exactly the keys of its kind (unknown or duplicate keys → reject); values are strings
without escape sequences, except `v`, which is the JSON number `1` (not `true`, `"1"`, `1.0`, `01`);
binary values are standard base64 with padding, canonical (they re-encode to the same text) and of
the exact size of §4.3; `hsid` is a lowercase canonical UUID; `qrpair.mac_auth` and
`qrpair.phone_auth` records are 17–512 bytes decoded (N12); `qrpair.reject` reasons only from the
list. The legacy fields `paired` and `status` are not part of any `qrpair.*` message.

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

**Identifier canonical form (L3, N6).** Pins are stored under the exact deviceId string carried
in the authenticated `ID_M`/`ID_P` item and under the canonical identity-key string (standard
base64 with padding of the 65-byte X9.63 key). Normative:
- `ID_P` deviceId MUST be a lowercase canonical UUID string; `ID_M` deviceId MUST be a canonical
  UUID string whose 16 bytes equal `mid` (compared by UUID value).
- On the QR path (phone PRECHECK, the `ID_M` check, Mac M4 steps 1–3, `replacePin`,
  `identifyAfterQrPairing`) every comparison and pin lookup is by UUID value: "not this device's own
  id", the repair target (R4) and the existing pin (E3, Q-2).
- One rule on both sides (§6.4): in mode `new`, a pin with the same UUID value under another
  spelling fails closed (one device never gets two pins); in mode `repair` the write uses the
  target's stored deviceId string.
- The legacy reconnect handshake keeps looking pins up by exact string, so legacy reconnect of
  QR-created pins keeps working.
- The `ID_*` items are fixed as listed (tag 0x45 before 0x43 in `T_4` is intended and pinned by
  the vectors, N12).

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
the length, prefix and range checks (`x < p`, `y < p`) are explicit (`hasValidPointEncoding`), and
only the curve equation is left to CryptoKit's import (B-1). The same validation applies to the
identity keys `IK_M` / `IK_P` in M3/M4. Both platforms must prove it with the shared negative
vectors, including valid points whose coordinate is sent as `c + p` (`xPlusP`, `yPlusP`), whose
reduced twins must be accepted. An all-zero `Z` aborts. The same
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
value after sending M4 (it knows `TH4` then). Its purpose is to detect the A3 race (§9.5). **Variant
B (owner decision after HW test 1):** the primary check is the phone's own screen. One offer locks on
the first valid M1 (§6.1), so the phone in the user's hand shows "Click Accept on <Mac>" exactly when
the Mac's prompt is for it; a phone that lost the race shows "This code was already used". The Mac
prompt says "Accept only if your phone is now asking you to click Accept". The code stays visible
as a small label ("Check code 482 913") for anyone who compares it; its derivation is unchanged.
This weakens the A3 defence only in human factors (a glance instead of six digits). The equivalence
holds for the **current** lock only: a phone can keep an old "Click Accept" screen after its locked
attempt was ended on the Mac (a forged RST, review 7 R7-1). So after any locked attempt in the same
window ended without pairing, the next prompt asks to compare the check code, shown large. It is not a MITM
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

### 6.0 Pairing modes and recovery authorization (R3-1, decision C)

Every QR offer (Mac) and every scan (phone) has exactly one **mode**, chosen by the local user
before the offer exists or the camera opens, and fixed for the whole session:

| Mode | Started by (local user action only) | Target | May create a pin | May replace a pin |
|---|---|---|---|---|
| `new` | Mac: "Pair New Phone…". Phone: "Scan pairing code" | none | yes, for a deviceId without a pin | **never** |
| `repair(target)` | Mac: "Re-pair <device>…" on that **phone's** row. Phone: "Re-pair <Mac>" on that Mac's row | exactly one deviceId that is pinned on this device when the user chooses it, with the stored name and the pinned key at that moment; on the Mac only a phone pin (E1) | no | only the target's pin |

Normative rules:

- **R1.** A QR recovery session MUST be initiated locally for one specific previously trusted
  device selected by the user.
- **R2.** A remote peer may participate in a locally initiated re-pair session, but may never
  create, select, or authorize the re-pair target. No network input — a deviceId in any message,
  a `pairing.cancel` status such as `identity_lost`, the legacy `paired` hint, an mDNS value, a
  key mismatch on reconnect, a field of any `qrpair.*` message — creates a `repair` session,
  chooses its target, or turns a `new` session into a `repair` session. A UI hint derived from
  such input MAY explain and MAY show the local "Re-pair <device>" entry of a device that is
  already pinned on this device; it MUST NOT open an offer or the scanner by itself, MUST NOT offer
  Forget, and MUST NOT name a target that is not pinned here.
- **R3.** Mode `new` MUST NOT replace or remove a pin, and MUST NOT be usable as a recovery path
  for "some new phone". If, in mode `new`, the peer authenticates as a deviceId that is pinned on
  this device with a **different** key, the session fails closed and nothing is written:
  - Mac: after verifying M4 (§6.4 order), `reject: failed`, close. The window says the phone is
    already paired and to use "Re-pair" on its row (no direct link to it, D8).
  - Phone: right after scanning, before dialling: if `mid` is pinned and SHA-256 of the pinned key
    ≠ `mfp`, abort with the "already paired" message (no network traffic).
- **R4.** Mode `repair(target)`:
  - Mac: only an M4 whose `ID_P` deviceId equals `target` by UUID value (N6) can complete. Any
    other deviceId — pinned or not — gets `reject: failed`, close, nothing written (D7: a targeted
    offer never creates a new pairing either).
  - Phone: only a QR whose `mid` equals `target` by UUID value is used; another Mac's code is
    reported in the scanner and scanning continues (nothing is dialled).
- **R4a (E1, E5).** On the Mac, a `repair` target is only a pin whose record carries the
  **verified platform** `android`. That field is written only together with a QR pin, from the
  `platform` item (0x45) of the verified M4; nothing else writes it — not discovery (the mDNS TXT
  `platform`, which keeps updating the descriptive `platform` field only), not a legacy reconnect,
  not any message field. Pins without a verified platform (six-digit pins, Mac↔Mac pins) offer no
  "Re-pair": a Mac↔Mac row says "<Mac> can't be re-paired in this version"; a phone row without it
  says "To pair <device> again, forget it here, then pair it as a new phone" (§10.3). Local
  metadata only narrows the choice; it never authorizes.
- **R5 (E2).** Each side decides from its **own** pin, independently of the other:
  - **Refresh:** the peer authenticates with the **same** key as the pin (mode `new` after a lost M6
    or a one-sided Forget, or a `repair` whose other side kept its key). No trust change: the key,
    the stored name and all per-device settings stay; only the record's time is refreshed, and the
    status marks (`blocked`, `forgottenThere`, `peerIdentityLost`, `stillPairedThere`) are cleared
    as after every completed connection (Q-4). No replace confirmation is shown on the phone.
  - **Replacement:** only in `repair(target)`, the peer authenticates as the target with a
    **different** key. The pin is replaced and the device's state reset (§6.4, D6). The stored
    name is kept (D10).
  - `replacePin` reports which of the two happened (§6.4); the UI says which (§10.3).
- **R6.** The target and the pinned key seen when the user chose it are bound to that offer or
  scan only. Cancel, expiry, failure, Reset Identity, a change of this device's own identity status
  and Forget of the target end the session and discard the binding (R3-6). Nothing persists.
- **R7.** Every prompt about a pinned device shows the **stored** name of that pin, never the
  name carried in `ID_M` / `ID_P` (R3-1c). After a replacement the stored name is kept (D10).

### 6.1 Mac offer lifecycle (one active offer per Mac, in memory only)

| State | Entered when | Leaves to |
|---|---|---|
| IDLE | — | SHOWING when the user chose "Pair New Phone…" or "Re-pair <device>…", this Mac's identity is available (not lost, unreadable or in conflict, §6.4) and the RNG succeeded |
| SHOWING(mode, pid, ps, mfp, createdAt, badBinders = 0) | QR shown | LOCKED on the first M1 passing §6.3; INVALID on expiry, Cancel, window closed, 5 bad binders, system sleep, screen sleep, screen lock, app quit, Reset Identity, any change of this Mac's identity status, Forget of the target |
| LOCKED | atomically with that M1 (main queue) | PAIRED or FAILED; the same events as above → FAILED (N9) |
| PAIRED / FAILED / INVALID | terminal; `ps`, keys and transcript erased | IDLE; a new code needs "New Code" |

- **Single use.** The QR becomes invalid at LOCKED, whatever the outcome. "New Code" while SHOWING
  invalidates the old offer first. Offers are never persisted; an app restart invalidates them.
- **Identity binding (R3-6).** `mfp` is computed from the identity key loaded when the offer is
  created. Before signing M3 the Mac recomputes SHA-256 of its current public key; if it differs
  from `mfp` (the identity changed meanwhile), the session fails (`reject: failed`).
- **Sleep-aware time (M6, N9).** Every QR deadline (offer expiry, §6.2 timers) is measured with a
  clock that counts system sleep (`ContinuousClock` on macOS 13+, or `mach_continuous_time`), never
  with uptime-based `DispatchTime`. On every M1 the Mac checks `now − createdAt ≤ 120 s` with that
  clock. Sleep, screen sleep and screen lock (`NSWorkspace.willSleepNotification`,
  `screensDidSleepNotification`, `com.apple.screenIsLocked`, OQ-13) invalidate SHOWING **and** fail
  LOCKED states.
- **Ending a locked session (D4).** Whenever the Mac ends a LOCKED session before PAIRED — Cancel,
  Decline, window closed, sleep, lock, a timeout, an identity change — it first sends
  `qrpair.reject` (`declined` for Decline/Cancel, `failed` otherwise), then closes, so the phone
  never mistakes it for an old build (L11).

### 6.2 Mac session states for a QR handshake

| State | Accepts (nothing else) | Next | Timeout (sleep-aware) |
|---|---|---|---|
| FRESH (incoming socket, mode `none`) | M1 → §6.3; legacy `pairing.offer` → §8.2 | QR_AWAIT_PHONE_AUTH after sending M2 and M3 | the generic 8 s connection timer, **cancelled** when M1 passes §6.3 |
| QR_AWAIT_PHONE_AUTH | M4 | §6.4 checks → QR_AWAIT_USER | 15 s from M1 |
| QR_AWAIT_USER | nothing (any message from the phone fails) | Accept → send M5 → QR_AWAIT_DONE; Decline → `reject: declined` | 120 s → `reject: failed` |
| QR_AWAIT_DONE | M6 | PAIRED: pin (§6.4), identification (§7.2) | **130 s** (D1: the phone may be asking its user to confirm a replacement, §6.5) |

QR timers replace the session's generic timers; the legacy 8 s and 120 s timers do not apply to a
session in mode `qr`. Any message outside its state, a duplicate, any non-`qrpair` message before
PAIRED, or a closed socket → FAILED: erase secrets, close (after `qrpair.reject` where §6.1 says),
offer INVALID if it was LOCKED. No retries inside a handshake.

### 6.3 Mac validation order for M1 (L7, N3) and errors

1. Session is in mode `none`, incoming, no deviceId, no pairing key (§7.1); otherwise close.
2. Strict decode of the raw line (§4.1, N5). Else `reject: failed`, close, **not counted**.
3. An offer exists and is not expired (§6.1). Else `reject: expired_or_unknown`, close.
4. `pid` equals the offer's `pid` (constant time). Else `reject: expired_or_unknown`, close, **not
   counted**. This check comes **before** any LOCKED check, so an unknown `pid` never learns that
   a pairing is in progress (N3).
5. Offer already LOCKED: `reject: busy`, close.
6. `eP` passes point validation (§5.2). Else `reject: failed`, close, not counted.
7. Binder verifies (constant time). Else `reject: failed`, close, `badBinders += 1`; at 5 the
   offer becomes INVALID ("The code was used incorrectly too many times").
8. Offer SHOWING → LOCKED (atomic on the main queue), session mode → `qr`, generic timer cancelled.
9. Generate `eM`, `nM`; derive keys; send M2 and M3.

Every `reject` is followed by closing the connection (N3). No state is changed and no key is
generated before step 8.

### 6.4 Pinning and identity rules (L1, R3-1 … R3-3, R3-6, R3-7)

**M4 checks on the Mac** (after decrypting and verifying `SIG_P` and `FIN_P`, §4.3), in order:
1. `ID_P` deviceId is a lowercase UUID string (N6) and its UUID value differs from this Mac's own
   (by value, N6). Pins are looked up by UUID value (E3).
2. If a pin exists whose deviceId equals `ID_P`'s **by UUID value but not as a string**: mode
   `new` → FAILED (no second pin for one device, N6); mode `repair` → the target's stored string is
   used for the write (the same rule as the phone, §4.3).
3. Mode rules R3/R4 (§6.0): mode `new` with a pinned deviceId and a different key → FAILED; mode
   `repair(target)` with any other deviceId → FAILED.
4. Remember for the write: the expected state of the pin — `absent`, `same key`, or (repair only)
   `the key pinned when the target was chosen`.

**Pin replacement API (R3-2).** Both platforms write QR pins only through one compare-and-set call:
`replacePin(deviceId, expected, newPin) → created | refreshed | replaced | failed`, where `expected`
is `absent` or `key K`. It writes only if the stored state equals `expected` at the moment of
writing, and reports `failed` otherwise. `refreshed` means `newPin` has the key already stored
(R5): only the time changes, no reset. `replaced` means another key: the reset below applies in the
same step. The lookup is by UUID value (E3); an existing pin keeps its stored deviceId string.
- Mac: one step on the main queue; the Keychain write result is checked and the in-memory state
  rolled back on failure.
- Android: under `TrustTransactions.lock` (the lock that also guards Forget, through `underLock`, and legacy completion), written with
  `SharedPreferences.commit()` and its result checked (never `apply()`).
- `DeviceRegistry.remember` (which refuses rebinding) stays the only writer for legacy refreshes;
  `MacTrustRegistry.remember` is never called directly for QR.

**Phone pin lookup (E3, A-4).** The phone finds an existing pin for `mid` by UUID value, not by
string. In mode `new`, a pin whose deviceId equals `mid` by value but not as a string fails closed
("already paired", no second pin for one Mac); in mode `repair` the write uses the target's stored
deviceId string. The same applies to the `ID_M` check against `mid` in M3 (§6.5).

**Write points.**
- **Phone, mode `new`:** on a verified M5, `replacePin(mid, expected: the state observed in
  PRECHECK — absent, or the pinned key that equals `mfp`, …)`
  (`created` or `refreshed`); only on success it sends M6. Failure: "Couldn't save the pairing",
  close.
- **Phone, mode `repair`, same key (R5 refresh):** `IK_M` from M3 equals the target's pinned key.
  On a verified M5: `replacePin(target, expected: that key, …)` → `refreshed`, then M6. No
  CONFIRM_REPLACE.
- **Phone, mode `repair`, different key (R3-3):** on a verified M5 the phone shows the confirmation
  state (§6.5 CONFIRM_REPLACE: stored name, "Replace", variant B). Only after the
  user confirms: `replacePin(target, expected: the key pinned when the target was chosen, …)` →
  `replaced`, then M6. Cancel or the 120 s timeout: close, nothing written. The check code exists only after M4 (it is
  derived from TH4), so no pin is ever written at M3.
- **Mac, both modes:** on a verified M6, `replacePin(deviceId, expected from step 4, …)` in the
  same main-queue step as §7.2; only on success it identifies the session.
- Nothing is written before these points; any earlier failure leaves both trust stores unchanged.

**A replacement is an atomic Forget plus a new pin (R3-1d, D6).** Together with the pin, in the
same step, the device's per-device state returns to safe defaults: feature and authorization
settings for that device, preferred/routed device choice, notification mirroring target, held BLE
link and media state, and the marks `blocked`, `forgottenThere`, `peerIdentityLost`,
`stillPairedThere` and any "pair your devices again" entry for it. The stored name is kept (D10).

**Other rules.**
- **Same key, already pinned:** allowed in both modes; a refresh, no trust change, no reset (R5).
- **Different key outside QR:** never accepted; a legacy reconnect with another key is blocked
  (decision C). Nothing is offered except Forget in Settings.
- **M6 lost:** the phone has the pin, the Mac does not. The phone's legacy reconnect is refused by
  §8.2. The user pairs again in mode `new`; the phone's pin has the same key, so it is allowed.
- **Legacy writes in QR builds (N1):** the legacy path only refreshes an existing pin
  (`evaluate == trusted` at confirm and again at completion, atomically with Forget); it never
  creates one.
- **Own identity (R3-6):** a QR offer or scan requires this device's identity to be available
  (Mac: `MacIdentity.status == .available`; Android: identity present). A lost, unreadable or
  conflicting identity first goes through the local recovery (Start Over); Start Over invalidates
  every offer and ends every QR session.
- **Start Over (A-5).** Start Over / Reset Identity is offered **only** while this device's own
  identity is in a local recovery state (lost, unreadable or in conflict, from local evidence) or
  from an explicit local Settings action with the D3 warning. It is never offered because of a
  peer's hint (`identity_lost`, `paired`, a mismatch). It keeps this device's deviceId, creates a
  new key and removes all its pins; keeping the deviceId is what lets peers re-pair it as the
  same `repair(target)` (R1).
- **Hints never authorize (R2, R3-4):** `paired` and `pairing.cancel` statuses belong to the
  legacy handshake only, are never part of `qrpair.*` (the strict decoder rejects them), and never
  lead to Forget.

### 6.5 Android states

| State | Event | Next |
|---|---|---|
| IDLE | "Scan pairing code" (mode `new`) or "Re-pair <Mac>" (mode `repair(target)`); identity available | PERMISSION (if needed) → SCANNING |
| SCANNING | valid QR (§3.2) | PRECHECK; invalid: inline message, keep scanning |
| PRECHECK (no network) | mode `new`: `mid` pinned with SHA-256(pinned key) ≠ `mfp` → FAILED "already paired" (R3). Mode `repair`: `mid` ≠ target by UUID value → inline "This code is from another Mac", back to SCANNING (R4) | RESOLVING |
| RESOLVING | `_bridgey._tcp.` with TXT `id` matching `mid` by UUID value | CONNECTING; 15 s: "Can't find your Mac" |
| CONNECTING | TCP up (outgoing dial, mode `qr` set before sending; `eP` and the binder computed before connecting, N4) | send M1 → AWAIT_RESP |
| AWAIT_RESP | M2 | AWAIT_MAC_AUTH; `reject`: its message; closed without reply: "Your Mac didn't respond" |
| AWAIT_MAC_AUTH | M3 verified (`mfp`, `SIG_M`, `FIN_M`, `ID_M` deviceId = `mid` by value) | send M4, show check code → AWAIT_DONE |
| AWAIT_DONE | M5 verified | mode `new`, or mode `repair` with `IK_M` = the target's pinned key (refresh, R5): pin (§6.4), send M6 → FINISHING. Mode `repair` with another key: CONFIRM_REPLACE. `reject: declined`: "<Mac> declined the pairing" |
| CONFIRM_REPLACE | user confirms "Replace" (variant B) | pin (§6.4), send M6 → FINISHING; Cancel → close, nothing written |
| FINISHING | the Mac's `features.update` in the new v1 session: the v1 encrypted payload under `session_key` with `sessionId = session_id`, which the Mac sends in the same step as its write (§7.2, D2, A-7) | PAIRED ("Paired with <Mac>"); session ends first → "<Mac> didn't finish pairing" |
| any | Cancel (close socket), unexpected message, socket closed, 15 s per step, 130 s in AWAIT_DONE, 120 s in CONFIRM_REPLACE, 15 s in FINISHING (elapsed-realtime clock, counts deep sleep) | FAILED: erase secrets, close |

One QR handshake at a time on the phone; a new scan cancels the previous one. App restart loses
in-memory state; the other side sees a closed socket and fails. The QR session is exempt from the
generic 30 s handshake watchdog; only these timers apply (N2).

## 7. Integration with the existing code

### 7.1 Session mode and roles (M3)

Every TCP session gets a mode, fixed by its first handshake message and **never changed**:

| Mode | Set when | Allowed handshake messages afterwards |
|---|---|---|
| `none` | session created | the one message that sets the mode |
| `legacy` | Mac or phone receives or sends `pairing.offer` / `pairing.answer` for a **trusted** deviceId | only `pairing.*` per today's `HandshakeGate`; every `qrpair.*` → close |
| `qr` | Mac: M1 passes §6.3 step 8. Phone: before it sends M1 on its QR dial | only the `qrpair.*` message expected in the current state; every `pairing.*` → close |

Role rules (enforced in the gate, not in the UI):

| Message | Accepted by | Never accepted by |
|---|---|---|
| `qrpair.init` | Mac, incoming session, mode `none` | any phone; any session the Mac dialled |
| `qrpair.resp`, `qrpair.mac_auth`, `qrpair.done` (M5), `qrpair.reject` | phone, on its own QR dial, mode `qr` | any Mac; any phone session it did not dial for QR |
| `qrpair.phone_auth`, `qrpair.done` (M6) | Mac, mode `qr`, in the matching state | any phone |

The mode is checked **before** `HandshakeGate` and before the routing guard, so a non-core message
in a QR session fails the session instead of being dropped. The gate's inputs grow to include
`mode`, `qrState` and `platformRole`; a naive port of the Mac rules to Android would accept
`qrpair.init`, which the table forbids.

### 7.2 Identification, existing sessions and the write step (M4, N2, R3-7)

- A QR session stays **unidentified** until PAIRED. While in mode `qr` it is excluded from the
  generic pending timeout, the Android 30 s watchdog and `identify()`.
- At PAIRED, in **one step** (Mac: one main-queue block; Android: under `TrustTransactions.lock`):
  1. `replacePin` (§6.4); on failure FAILED, nothing else happens;
  2. every other session of that deviceId — connected, pending, or held in `CompletionGate` — is
     ended without reconnect, so no older session can complete afterwards against the new pin;
  3. the QR session is identified with a dedicated call (e.g. `identifyAfterQrPairing`) that,
     unlike `identify()`, replaces the existing entry of the same deviceId (and only that one), and
     is marked **connected** directly (no `CompletionGate` hold: the phone's M6 already proved its
     acceptance) with `pairingKey = session_key` and `Session.id = session_id` (Q-3);
  4. the per-device reset of §6.4 is applied when `replacePin` returned `replaced` (not on
     `created` or `refreshed`);
  5. the Mac sends its `features.update` in the v1 session as its **first** message there, which
     ends the phone's FINISHING (§6.5). In FINISHING the phone treats any other message as the end
     of the session ("didn't finish"); afterwards it sends its own `features.update` as usual.
- Legacy completion stays fail-closed: the Mac's legacy `saveTrust` must check its result and not
  mark a session connected when the write failed (R3-7); Android already re-checks
  `evaluate == trusted` under `TrustTransactions.lock`.
- Re-pairing a currently connected phone (same key) ends in exactly one connected session.

### 7.3 Connection limits (M1, M2, N4)

- **Mac:** at most 16 unidentified incoming sessions in mode `none`, and at most 4 from one remote
  address. When full, a new incoming connection evicts the oldest mode-`none` session of the
  address holding the most slots (never one in mode `qr` or `legacy`). At most one session in mode
  `qr` (the one that locked the offer).
- **Android:** incoming mode-`none` sessions ≤ 16 with the same per-address rule; outgoing dials ≤ 8,
  never displaced by incoming ones; the QR dial is outgoing and always has a slot. The phone
  computes `eP` and the binder before connecting, so M1 follows the TCP connect immediately.
- These limits are part of the QR change.

### 7.4 Other integration rules

- **Legacy `pairing.answer` binding (L10):** a legacy `pairing.answer` must carry the deviceId the
  session expected; otherwise close.
- **Strict decoding (N5):** `qrpair.*` lines are decoded only by the strict decoder of §4.1 over the
  raw line (implemented: `QrPairingMessage` / `StrictJSON`), never by the lenient app decoders.
- **Scanner input (N7):** the in-app camera scanner is the only source of a QR string. Shared text,
  shared images, gallery images, the clipboard and intents (`ACTION_SEND` included) never reach the
  QR parser.
- **Logging (N10, L5):** diagnostics record only `qr_offer created / locked / paired /
  failed(reason)` and `session origin = qr`. Never `pid`, `ps`, `hsid`-derived values beyond today's
  session pseudonym, keys, MACs, the check code, the URI, a decoded QR string, host or port, or an
  exception message from a QR parse path (exception messages can echo input).
- **Names (N11):** names from `ID_M`/`ID_P` (shown only for a new pairing, R7) are stripped of
  Unicode control, format and bidirectional characters (Cc, Cf, bidi controls) before display and
  shown with a length limit.
- **BLE** is untouched; it never performs a new pairing, and QR-created pins have the existing format.

## 8. Compatibility and downgrade

### 8.1 Existing trusted devices

Pins are unchanged. Existing pairs — phone↔Mac and Mac↔Mac — keep reconnecting through the
legacy reconnect handshake (mode `legacy`). Pins created by the old six-digit pairing could in
theory have been created under F1; nothing proves that they were. No forced re-pairing, and no
re-verification action: an existing pin is replaced only by a locally chosen QR re-pair of that
device (decision C, §6.0, §6.4).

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
6. The interim recovery of the identity milestone is removed in the same release (R3-4): "Pair
   Again…" / "Pair again" and `forgetAndPairAgain` (Forget + six-digit pairing), the legacy
   new-pairing branch with its code prompt, and the Mac's dial to unpinned peers. `ConfirmGate`
   rejects `unknown` in every legacy confirm. The `paired` hint and `pairing.cancel` statuses
   remain explanations only and point to the local "Re-pair <device>" entry (R2); they never lead
   to Forget.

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
| 9.5 | A3 photographs the QR and races the real phone | **Limited** (variant B: the user checks that the phone in hand asks for Accept; the code is an optional label) | First valid M1 locks the offer. 120 s real-time lifetime, invalid on sleep/lock, single use; the Mac's prompt asks to accept only if the phone in hand asks for Accept, the check code is a label (§5.5); the real phone gets `busy` and says "This code was already used". **After a stopped locked attempt in the same window** (review 7, R7-1: e.g. a forged RST leaves the phone on an old "Click Accept" screen) the next prompt asks to compare the check code, shown large |
| 9.6 | Screen capture, recording or sharing of the QR (OQ-10) | **Not prevented**, limited only by lifetime and single use | `NSWindow.sharingType = .none` gives no protection: Apple documents it as "A legacy constant that macOS no longer uses … Don't use this value to hide or omit content from being captured" ([Apple](https://developer.apple.com/tutorials/data/documentation/appkit/nswindow/sharingtype-swift.enum/none.md)); ScreenCaptureKit ignores it on macOS 15+ ([report](https://github.com/tauri-apps/tauri/issues/14200)). The design does not use it as a security boundary. The QR window offers no copy, save or share |
| 9.7 | A1 DoS against pairing | **Limited** | Unknown `pid`, malformed M1: cheap reject, offer untouched; bad binders need the real `pid` (QR only); connection caps with oldest-first eviction (§7.3); 15 s handshake steps. A1 can always cut TCP |
| 9.8 | Secrets in logs, diagnostics, crash reports, clipboard | **Limited by rule** | `ps`, `pid`, the URI, the QR image, ephemeral private keys, `ES`/`HS`/`MS`, derived keys, MACs and the check code are never logged, exported or copied; only state names and short reasons. The scanner library must not log decoded text (OQ-11). Zeroization is best effort |
| 9.9 | User scans an attacker's QR | **Out of scope** | The in-app scanner is the only entry point (no `bridgey://` intent filter in `AndroidManifest.xml`); the phone shows the Mac's authenticated name |
| 9.10 | Compromised paired device (A4) | **Out of scope** | Revocation is Forget |
| 9.11 | Compromised Mac identity key | **Out of scope** | With `SK_M` and the QR an attacker can impersonate the Mac; with `SK_M` alone it lacks `ps` |
| 9.12 | Downgrade to six-digit pairing, including via Mac↔Mac or a claimed platform | **Prevented** in QR builds | §8.2: no legacy new pairing, no exceptions |
| 9.13 | Forward secrecy of the session key | **Provided** | Ephemeral ECDH; a later leak of `ps` or identity keys does not reveal recorded sessions |
| 9.14 | Weak randomness | **Prevented by rule** | RNG failure aborts (§3.2) |
| 9.15a | Misbinding by recovery: a peer (A1, A3 with a photographed code, A4) chooses or changes which pin is replaced, or replaces a pin through mode `new` or a hint | **Prevented** | Only a locally chosen `repair(target)` session can replace a pin, and only the target's (§6.0 R1–R4a); mode `new` fails closed on a pinned deviceId with another key; mode and target never travel on the wire (R2); the replace prompt shows the stored name (R7) |
| 9.15b | Taking over the **chosen** target: in a Mac `repair(target)` offer, A3 with the photographed QR and the target's deviceId (public in mDNS TXT `id`) wins the race; or, in a phone `repair(Mac)` scan, the user scans a QR shown by another device that carries the target's `mid` | **Limited** (as 9.5) | Only the check code and the user's Decline / Cancel stop it. Recovery cannot rely on the old key (it is lost by definition), so assumption (a) carries the phone side. Impact: the attacker holds the pin of a trusted device under its stored name (D10), with settings reset (D6). §13 |

## 10. UX and scanner requirements

### 10.1 Android QR library (decided 2026-11-08)

**ZXing core (Java) with an own CameraX analyzer**, Apache-2.0, version pinned in
`android/app/build.gradle.kts`, CVEs tracked (N8). Reasons: pure Java, so attacker-controlled
images are parsed in a memory-safe language inside the app process. zxing-cpp (native code per
ABI) is rejected for that reason; zxing-android-embedded is outdated; ML Kit is rejected because it
sends usage metrics to Google (conflicts with "no telemetry", `SECURITY.md`). The analyzer must not
log decoded text (OQ-11).

### 10.2 Android camera and permission

- Add `CAMERA` and `<uses-feature android:name="android.hardware.camera" android:required="false"/>`.
- Ask only when the user taps "Scan pairing code" or "Re-pair <Mac>"; show a short rationale first
  when Android says one is due.
- Denied: "Camera access is off" with "Open settings"; nothing else is blocked; no weaker fallback
  (D5).
- Frames are analysed in memory only, never saved; decoded text is never logged.
- New OS permission and dependency ⇒ security-reviewer review (project rule).

### 10.3 Flows and copy (normative strings; Mac buttons Title Case, Android sentence case)

The check code is labelled "Check code", never "Pairing code" ("pairing code" is the QR). It is
shown grouped as `482 913`. Names in prompts about a pinned device are the stored names (R7).
Rows derived from hints state only what this device knows, never the peer's state as a fact
(N12, A-5). The revision-5 rows (refresh, Mac↔Mac, conditional hints) are drafts for the UX
review before phase 2 UI.

| Situation | Mac | Phone |
|---|---|---|
| Entry, new pairing | "Pair New Phone…" (panel when nothing is paired, panel footer, Settings) | "Scan pairing code" |
| Entry, re-pair (R1) | "Re-pair <device>…" on that phone's row (panel Needs attention, Settings) | "Re-pair <Mac>" on that Mac's row (card, Settings) |
| Mac↔Mac row (E1) | no Re-pair; "<Mac> can't be re-paired in this version." | — |
| Phone row without a verified platform (E5) | no Re-pair; "To pair <device> again, forget it here, then pair it as a new phone." | — |
| QR shown | window "Pair New Phone" / "Re-pair <device>": "Scan this code with your phone" / "…with <device>", steps "1. Open Bridgey on your Android phone. 2. Tap Scan pairing code. 3. Point the camera at this code.", "Code expires in 1:45", New Code, Cancel | scanner: "Point the camera at the code on your Mac." / "…on <Mac>." |
| Not a code / newer version | — | "This isn't a Bridgey pairing code." / "Update Bridgey on this phone to use this code." |
| Re-pair, another Mac's code (R4) | — | inline: "This code is from another Mac. Scan the code on <Mac>." (keeps scanning) |
| Connecting | "Connecting to a phone…" · "Keep Bridgey open on your phone." · Cancel | "Connecting to your Mac…" · "Keep both devices on the same Wi‑Fi network." · Cancel |
| Check, new pairing | "Pair with “<phone>”?" · "Check code" · 482 913 · "Make sure <phone> shows the same code. If your phone shows a different code or none, click Decline." · Decline / Accept | "Check code" · 482 913 · "Make sure <Mac> shows the same code, then click Accept on the Mac." · Cancel |
| Check, Mac refreshes (mode `new`, phone already paired with the same key, R5, Q-5) | "Pair with “<stored name>”?" · "<stored name> is already paired with this Mac. Accepting reconnects it; nothing is replaced." · Check code · Decline / Accept | normal check screen |
| Check, Mac refreshes (repair, same key, R5) | "Re-pair “<stored name>”?" · "<stored name> is still set up with this Mac. Accepting reconnects it; nothing is replaced and its settings stay." · Check code · Decline / Accept | normal check screen; after M5 no confirmation, "Finishing…" |
| Check, Mac replaces (repair, different key) | "Re-pair “<stored name>”?" · "<stored name> was paired with this Mac before. Accept only if you started over on <stored name>. The earlier pairing is replaced, and settings for <stored name> on this Mac start fresh." · Check code · Decline / Accept | normal check screen |
| Phone replaces (repair), before M5 | "Finishing…" · "If <phone> asks you to confirm, confirm there." | "Check code" · 482 913 · "Click Accept on <Mac>." · Cancel |
| Phone replaces (repair), after M5 (R3-3) | as above | "Replace pairing with <Mac>?" · "<Mac> accepted. The earlier pairing is replaced, and settings for <Mac> on this phone start fresh." · Replace / Cancel (variant B: a consent to the destructive replacement; comparing codes there adds nothing, §9.15b) |
| Check, variant B (supersedes the "Make sure … same code" texts above) | prompt text "Accept only if your phone is now asking you to click Accept." (refresh/replace rows: "… if <stored name> is now asking you to click Accept"); "Check code 482 913" as a small label | "Click Accept on <Mac>" · "<Mac> is asking whether to pair with this phone." · "Check code 482 913" label · Cancel |
| Notifications (variant B) | banner while the QR window is not in front: "Pair with “<phone>”?" / "Re-pair “<stored name>”?" · "Open Bridgey to accept or decline."; "<phone> is paired". The window comes forward for the prompt | heads-up while Bridgey is in the background: "Click Accept on <Mac>", "Replace pairing with <Mac>?" · "Open Bridgey to finish re-pairing.", "Paired with <Mac>", failures. Never the check code, the QR or its URI (N10); lock-screen version "Bridgey pairing" |
| New pairing meets a paired device with another key (R3) | "“<stored name>” is already paired with this Mac" · "Nothing was changed. If you started over on <stored name>, close this window and click Re-pair <stored name>… next to it." · Close | "<Mac> is already paired with this phone" · "Nothing was changed. If you started over on <Mac>, go back and tap Re-pair <Mac>." · Close |
| Re-pair offer scanned by another phone (R4) | "This code was only for <device>" · "Another phone scanned it. Nothing was saved." · New Code / Close | "Pairing stopped" · "Nothing was saved. Follow the steps shown on your Mac." |
| Finishing / done (D2) | "Finishing…" → "<phone> is paired" · Done | "Finishing…" → "Paired with <Mac>" · Done; session ends first: "<Mac> didn't finish pairing" |
| Expired / sleep / lock | "This code has expired" / "Code cancelled · This Mac went to sleep, so the code stopped working." / "…The screen was locked…" · New Code | "This code has expired · On your Mac, click New Code, then scan again." / "Pairing stopped · Nothing was saved…" |
| Used by someone else (busy) | (prompt shows a phone the user does not hold → Decline) | "This code was already used · If your Mac is asking you to accept a phone, click Decline there. Then click New Code and scan again." |
| Wrong Mac | — | "Couldn't confirm it's the Mac you scanned · Nothing was saved. Scan the code on your Mac again." |
| Mac not found / no reply | — | "Can't find your Mac · Make sure your phone and Mac are on the same Wi‑Fi network, then scan again." / "Your Mac didn't respond · Make sure Bridgey is open and up to date on your Mac…" |
| Declined / cancelled | "Pairing declined · Nothing was saved." / "<phone> cancelled pairing · Nothing was saved." | "<Mac> declined the pairing · Nothing was saved." |
| Save failed | "Couldn't save the pairing · Nothing was changed on this Mac…" | "Couldn't save the pairing · Nothing was changed on this phone…" |
| Camera | — | rationale "Allow camera? · Bridgey uses the camera only to scan the pairing code on your Mac. Nothing is recorded or sent." / denied "Camera access is off" · Open settings / no camera "This phone has no camera" |
| Own key lost (local recovery) | "This Mac needs to be set up again" · "Bridgey on this Mac can't recognise your phones anymore. Start over, then pair each phone again by scanning a code." · Start Over… | "This phone needs to be set up again" · "…Start over, then pair each Mac again by scanning its code." · Start over |
| Start Over warning (D3) | "Start Over on This Mac?" · "This Mac forgets <list of every paired device> and is set up again. Afterwards, pair each phone again by scanning a code. Nothing on your phones is deleted." + for each Mac↔Mac pair: "“<Mac>” can't be paired with this Mac again in this version." · Start Over / Cancel | "Start over on this phone?" · "This phone forgets <list> and is set up again…" · Start over / Cancel |
| Other side may be in recovery (hint, R2, A-5) | "Waiting for <device> · If <device> says it needs to be set up again, follow the steps there. Then click Re-pair <device>… here." · Re-pair <device>… | "Waiting for <Mac> · If <Mac> says it needs to be set up again, follow the steps there. When it shows a code, tap Re-pair <Mac>." · Re-pair <Mac> |
| Other side may have forgotten this device (hint, R2, A-5) | "Not connected · <device> may no longer be paired with this Mac. If so, click Re-pair <device>… and scan the code with <device>." | "Not connected · <Mac> may no longer be paired with this phone. If so, click Pair New Phone on the Mac, then tap Re-pair <Mac> here and scan the code." |
| Key mismatch on reconnect | "Not connected · couldn't confirm it's your device"; nothing offered here | same ("…your Mac") |
| Another Mac tries to pair | not offered (decision A) | — |

### 10.4 Mac QR window

A separate window (not the menu-bar panel, which closes on focus loss): "Pair New Phone" or
"Re-pair <device>". `CIQRCodeGenerator`, message = the URI as ASCII, correction M, nearest-neighbour
scaling, quiet zone of 4 modules, black on white in both appearances. Closing the window = Cancel
(§6.1). After M1 the QR disappears. No copy, drag, save or share of the image or URI; no reliance on
`NSWindow.sharingType` (§9.6). Accept is never the default button; Esc = Decline/Cancel.

### 10.5 Forget

Forget stays a local action in Settings (Mac) and on the device card (Android), with a confirmation
naming the device: "…To use it again, pair them again by scanning a new code." After a one-sided
Forget the other side's reconnect is refused (§8.2); that side cannot tell why (a plain close), so
it shows the device as not connected rather than claiming it "no longer trusts" it (N12).

### 10.6 Accessibility and D5

- The check code is announced digit by digit in groups ("Check code 4 8 2, 9 1 3") on both
  platforms; state changes are announced (macOS 13: `NSAccessibility.post(... .announcementRequested)`;
  Android: live regions, `paneTitle`, headings).
- Keyboard: every control reachable; Esc = Cancel/Decline; Return only on Done.
- State is never carried by colour alone; text and symbol; QR black on white.
- When the phone moves from waiting to CONFIRM_REPLACE, focus stays on the code and the confirm
  button is added below it.
- **D5:** there is no non-camera path in QR v1. This is a known limitation (§13), not an invitation
  for another channel: no manual code entry, no clipboard, no shared-text path.

## 11. Test plan

### 11.1 Shared vectors (Swift and Kotlin produce identical bytes)

Fixed `ps`, `pid`, `hsid`, `mid`, `mfp`, both ephemeral private keys, `nP`, `nM`, test identity
keys and names → expected `CTX`, every `T_x`, `ES`, `binder_key`, `binder`, `Z`, `HS`, `TH2`,
handshake secrets, keys, IVs, finished keys, sealed M3/M4, `TH4`, `MS`, `DONE_*`, `check`,
`session_key`, `session_id`. ECDSA is randomized: signatures are verified, and fixed test
signatures are injected where transcript bytes depend on them. One shared JSON vector file.
Vectors exist and pass on both platforms **before** any network integration.

Test-only injection: the state machines accept fixed ephemeral keys, nonces and handshake ids so that the tests can
replay this vector. Production call sites must keep the secure defaults and never use that injection; the standing
review requirement is in `AGENTS.md` ("Standing review requirement: QR pairing call sites").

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
| Mode `new` (Mac), M4 = pinned deviceId with another key | `reject: failed`, pin unchanged, "already paired" (R3) |
| Mode `new` (phone), scanned `mid` pinned with another `mfp` | abort before dialling, pin unchanged (R3) |
| Mode `repair(target)` (Mac), M4 = another deviceId, pinned or new | `reject: failed`, nothing written (R4, D7) |
| Mode `repair(target)` (phone), QR of another Mac | inline message, keeps scanning, nothing dialled (R4) |
| No network input (`identity_lost`, `paired:false`, mismatch, any `qrpair.*` field) opens or retargets a re-pair | no offer, no scanner, no mode change (R2) |
| Replace prompt shows the stored name even if `ID_*` carries another | stored name shown (R7) |
| Phone repair: Cancel in CONFIRM_REPLACE, or 120 s | nothing written, connection closed (R3-3) |
| Phone repair: user confirms 60 s after Mac Accept | Mac still waiting (130 s), pairing completes (D1) |
| Pin changed between M4 and the write (Forget, other session) | `replacePin` fails, FAILED, nothing written (R3-2) |
| Replacement | per-device settings, routing, notification target, BLE/media state and marks reset; stored name kept (D6, D10) |
| A legacy session held in `CompletionGate` when the QR pin is written | ended in the same step, never completes (R3-7) |
| Mac LOCKED session ended by Cancel, sleep or lock | `qrpair.reject` sent before close (D4) |
| Identity reset / identity status change / Forget of target during an offer | offer INVALID, session FAILED (R3-6) |
| `busy` with an unknown `pid` | `expired_or_unknown`, connection closed (N3) |
| A `qrpair.*` line with `paired` or `status` | rejected by the strict decoder (R3-6) |
| Mac `repair` offer, M4 with the correct `ps` and the target's deviceId but another key | check prompt with the code; pin replaced only after Accept (9.15b, A-1) |
| Re-pair for a Mac↔Mac pin (UI and API) | not offered, no offer can be created (E1, A-2) |
| Repair with the same key, both platforms | `refreshed`: no CONFIRM_REPLACE, settings and marks unchanged, one connected session (E2, A-3) |
| Repair with another key, both platforms | `replaced`: phone confirms after M5, reset of §6.4 (E2) |
| Phone pin stored as an uppercase deviceId, `ID_M` / `mid` in lowercase | no second pin: mode `new` "already paired", `repair` writes under the stored string (E3, A-4) |
| Hint `identity_lost` while the peer's own identity is healthy | the peer offers no Start Over; the hint row uses the conditional copy (A-5) |
| FINISHING ends on the Mac's `features.update` under `session_key`; another message or none in 15 s | PAIRED / "didn't finish" (A-7) |
| Forget during a legacy reconnect (N1) | the reconnect never creates or restores a pin (A-7) |
| Legacy `saveTrust` fails (simulated) | session not marked connected (R3-7, A-7) |
| Point with a coordinate sent as `c + p` (`xPlusP`, `yPlusP`), as `eP`, `eM`, `IK_M` or `IK_P` | rejected; its reduced twin accepted (B-1, implemented for the point functions in phase 1) |
| `qrpair.*` line with a non-ASCII character in a key (e.g. U+212A in `ephemeralKey`) | rejected by both decoders (B-2) |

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
| OQ-1 | Is the PSK-plus-signature composition sound as specified (RFC 9846 App. F.1 says MUST NOT without another specification; RFC 9973 does not cover a PSK as the client's only authentication), with the phone authenticated by `ps` plus the check code (§2), or should it follow a Noise pattern literally? | Open — human cryptographer |
| OQ-2 | Is the binder over `CTX ‖ T_1'` a faithful analogue of the TLS ext binder? | Reviews 1 and 3: same structure; human confirmation open |
| OQ-3 | One GCM record per direction with nonce = IV (D2)? | No objection; human confirmation open |
| OQ-4 | Export into the v1 session key (D3) | Decided (B); human confirmation open |
| OQ-5 | Phone consent | Mode `new`: scan, no extra tap. Mode `repair` with another key: explicit "Replace" after M5 (R3-3, variant B) |
| OQ-6 | EC point validation | Requirement (§5.2). Android: explicit length, prefix, range and curve check (implemented). Mac: explicit length, prefix and range check, curve equation by CryptoKit (implemented, B-1). Both proven by the shared vectors including `xPlusP` / `yPlusP` and their reduced twins |
| OQ-7 | 5 bad binders per offer, 120 s lifetime | Default kept |
| OQ-9 | Endpoint hint for networks without mDNS | Not in v1 |
| OQ-10 | `NSWindow.sharingType` | Resolved: no protection, not used (§9.6) |
| OQ-11 | Scanner library | Decided: ZXing Java core (§10.1); no logging of decoded text to verify |
| OQ-12 | Secure Enclave for the Mac identity | Implemented for new identities; `mfp` is the same X9.63 hash |
| OQ-13 | `com.apple.screenIsLocked` delivery on the target macOS versions | Open — verify on hardware |
| OQ-14 | Does `ContinuousClock` advance during sleep as documented? | Open — verify on hardware |

### 12.2 Checklist for security review 5

- [ ] §6.0 R4a: repair only for phone pins (E1); Mac↔Mac rows offer nothing.
- [ ] §6.0 R5, §6.4, §6.5, §7.2: refresh vs replacement is unambiguous on both platforms; reset only
      on `replaced`; `replacePin` result values (E2).
- [ ] §6.4: phone pin lookup by UUID value; no second pin; repair writes under the stored string (E3).
- [ ] §6.4 Start Over: only in local recovery or explicit Settings; keeps the deviceId (A-5).
- [ ] §9.15a/b and §13: prevented vs limited cases stated correctly (A-1).
- [ ] §2, OQ-1: citations RFC 9973 / RFC 9257; phone authentication = `ps` + check code (A-6).
- [ ] §6.5 FINISHING message; §11.2 new rows (A-7).
- [ ] §4.1 printable ASCII (B-2); §5.2 / OQ-6 Mac range check and vectors (B-1).
- [ ] Phase 1 code: `hasValidPointEncoding` on ephemeral and identity keys; vectors `xPlusP`,
      `yPlusP`, `reducedTwins`.
- [ ] Residual risks (§13) stated; human cryptographic review still required.

## 13. Residual risks (accepted for QR Pairing v1)

| Risk | Origin | Why it remains | Who can exploit it | Planned fix |
|---|---|---|---|---|
| **F3** replay inside a session: a captured ciphertext can be re-sent with a new plaintext `messageId` | v1 record layer: `messageId` outside AEAD, 256-entry plaintext id cache (`Pairing.swift:4377–4381`) | Decision B | A1 on-path | Record layer v2 (§14) |
| **F4** reflection: one key for both directions | v1 `encrypt()` (`ProtocolCrypto.swift:51–57`) | Decision B | A1 on-path | Record layer v2 |
| **F5** unauthenticated metadata and plaintext control messages (`kind`, `files.cancel`, acks) | v1 framing | Decision B | A1 on-path | Record layer v2 |
| F6 input replay on the input channel | input framing | Out of scope | A1 on-path | Record layer v2 |
| F7 BLE identity disclosure | BLE handshake | Out of scope | A2 | BLE handshake v2 |
| A3 race with a photographed or captured QR | optical channel | Only limited (lifetime, single use, check code, Decline) | someone who sees the screen within 120 s and is on the LAN | — (inherent) |
| Takeover of the chosen re-pair target (§9.15b) | recovery cannot use the lost key; target deviceId is public (mDNS TXT `id`) | Only the check code and the user's Decline / Cancel; the phone side rests on assumption (a) | A3 on the LAN during a Mac re-pair offer; a device showing a QR with the target's `mid` | — (inherent to recovery); mode binding in the CTX is a follow-up (§14) |
| Screen capture of the QR | macOS offers no capture exclusion for normal windows | §9.6 | local malware or screen sharing | — |
| Random-nonce limit of the v1 key (~2^32 records) | v1 record layer | Far above real sessions | — | Record layer v2 (counter nonces) |
| Pins from the old six-digit pairing might stem from F1 | history | No evidence; forced re-pairing not justified | — | — (QR replaces a pin only in recovery, decision C) |
| No new Mac↔Mac pairing | decision A | Feature gap, not a vulnerability | — | future Mac↔Mac pairing design |
| No non-camera pairing path | D5 | No alternative security channel by decision | — (accessibility limitation, not an attack) | — |
| Interim "Pair Again" (Forget + six-digit pairing) offered from an unauthenticated hint | identity milestone (PAIRAGAIN-1, R3-4) | **Removed** with the legacy new pairing (§8.2, 2026-11-09) | — | — |
| Variant B relies on the user glancing at the phone | owner decision after HW test 1 | The check code is only a label except after a stopped attempt in the same window (R7-1) | A3 + A1 with an inattentive user | — (accepted; the code stays visible) |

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
7. **Mode binding** (review 4 follow-up): consider binding the mode (`new` / `repair`) into `CTX`,
   so each side knows the other's intent. Not in v1.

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

Revision 4 makes each of them normative: N1 §6.4 "Legacy writes"; N2 §6.5, §7.2, §7.3, §6.4
(`replacePin` with `commit()` under `TrustTransactions.lock`); N3 §6.3; N4 §7.3, §6.5; N5 §4.1, §7.4
(implemented in phase 1); N6 §4.3, §6.4 step 1–2 (implemented for `ID_P` in phase 1); N7 §7.4; N8
§10.1; N9 §6.1, §6.2; N10 §7.4; N11 §7.4, §6.0 R7; N12 §4.1, §4.3, §10.5. `qrpair.done` stays one kind
for M5 and M6, separated by role and state (§7.1).

### 15.2 Security review 3 findings (2026-11-08) and their status in revision 4

| # | Severity | Finding | Revision 4 |
|---|---|---|---|
| R3-1 | Medium | Recovery replaced whichever pinned deviceId the peer claimed (misbinding); generic "Pair new phone" could take over a pairing; prompt used the peer's name; replacement kept per-device state | §6.0 modes and R1–R7, §6.4 reset, §9.15, §10.3 |
| R3-2 | Medium | Pin writes through `DeviceRegistry.remember` cannot replace; a direct write would skip checks | §6.4 `replacePin` compare-and-set |
| R3-3 | Low | The phone's replace confirmation was placed before the check code exists | §6.4 write points, §6.5 CONFIRM_REPLACE, OQ-5 |
| R3-4 | Medium | Interim "Pair Again" from an unauthenticated hint (implemented code) | §8.2 item 6, §13; `SECURITY_STATUS` PAIRAGAIN-1 |
| R3-5 | Low | N1–N12 only listed | §15.1 mapping above; normative text in §4, §6, §7, §10 |
| R3-6 | Low | Identity state, marks and legacy fields not tied to QR | §6.0 R6, §6.1, §6.4 "Own identity", "Hints never authorize", §4.1 |
| R3-7 | Low | A held legacy session could complete after a QR replacement; `saveTrust` ignores its result | §7.2 one-step write, legacy fail-closed |
| R3-8 | Info | Obsoleted RFC 8446 citations; App. F.1 not cited | §2 citations, OQ-1 |

### 15.3 Security review 4 findings (2026-11-08) and their status in revision 5

Verdict of review 4: APPROVE WITH CONDITIONS, no finding reopened.

| # | Severity | Finding | Revision 5 |
|---|---|---|---|
| A-1 | Low | §9.15 claimed "Prevented" also for the takeover of the chosen target | §9.15a / §9.15b, §13, §11.2 |
| A-2 | Low | A repair offer could target a Mac↔Mac pin | E1, §6.0 table and R4a, §10.3, §11.2 |
| A-3 | Low | Repair with the same key was ambiguous (R5 vs CONFIRM_REPLACE vs reset) | E2, §6.0 R5, §6.4 `replacePin` results and write points, §6.5, §7.2, §10.3, §11.2 |
| A-4 | Low | Phone pin lookup by value not specified | E3, §6.4 "Phone pin lookup", §11.2 |
| A-5 | Low | Hint copy stated the peer's state as fact; Start Over rules not normative | §6.4 "Start Over", §10.3 conditional rows, §11.2 |
| A-6 | Info | RFC 8773 cited from memory; phone authentication not stated | §2, OQ-1, §16 |
| A-7 | Info | FINISHING message unnamed; missing N1 / `saveTrust` tests | §6.5, §7.2 step 5, §11.2 |
| B-1 | Medium (potential) | Mac range check of point coordinates not proven; no `y ≥ p` vector | E4, §5.2, OQ-6; **implemented**: `hasValidPointEncoding` (ephemeral and identity keys), vectors `xPlusP` / `yPlusP` and `reducedTwins` in the reference and JSON, tests on both platforms. CryptoKit on macOS 27 was observed to reject both vectors as well; the explicit check removes the dependence |
| B-2 | Low (potential) | Swift key comparison uses Unicode equivalence (U+212A = "K") | §4.1 printable ASCII; **implemented** in both decoders (`StrictJSON`, `StrictJson`: raw-byte check 0x20–0x7E, only the space between tokens), with negative tests (U+212A, Cyrillic o, combining mark, no-break space, tab/LF/CR, NUL, DEL, BOM) |
| B-3 | Low | Test and fuzz coverage gaps | open, phase 2 test work (§11.2 rows; shared negative section, seeded fuzz with oracle, leading-zero vector, on-device provider test) |
| B-4 | Low | One-shot (key, IV) not enforced by the API; `pid` comparison | **implemented**: sealing only through `OneShotSealer` (second call fails; the first call consumes it) on both platforms; `pidEquals` (constant time, 16 bytes) on the Mac for §6.3 step 4. Phase 2 must create exactly one sealer per direction per handshake |

### 15.4 Security review 5 findings (2026-11-08) and their status in revision 6

Verdict of review 5: APPROVE WITH CONDITIONS; B-1 confirmed correct.

| # | Severity | Finding | Revision 6 |
|---|---|---|---|
| Q-1 | Medium | R4a relied on the `platform` field, which mDNS writes | E5, §6.0 R4a (verified platform from M4 only; legacy pins no Re-pair), §10.3 |
| Q-2 | Low | E3 "never by string" vs §4.3 "by exact string"; Mac/phone asymmetry | §4.3, §6.4 step 2 |
| Q-3 | Low | Phase of the QR session after identification; FINISHING message order | §7.2 steps 3 and 5 |
| Q-4 | Info | Refresh "marks unchanged" contradicted completion behaviour | R5 |
| Q-5 | Info | `expected` as a disjunction; Mac refresh row in mode `new` | §6.4 write points, §10.3 |
| Q-6 | Info | `SECURITY_STATUS.md` out of date | open (documentation) |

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
report on ScreenCaptureKit ignoring it. SIGMA is cited from earlier research, not re-read.
Revision 5: RFC 9973 §5.2, §7 and RFC 9257 §4, §4.1 as read by security review 4 (RFC 8773 is
obsoleted by RFC 9973). `ContinuousClock` sleep behaviour is cited from platform documentation
knowledge and is listed as OQ-14.
