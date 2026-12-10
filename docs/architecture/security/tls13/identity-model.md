# Identity model (revision 2)

Status: PROPOSAL, revised after the independent security review (finding R1; see
[remediation.md](remediation.md)). Decision IDs refer to [decisions.md](decisions.md).
Tags: **[V]** verified in repository/SDK · **[P]** proposed · **[U]** unknown · **[S#]** needs spike S#
(spikes are defined in [migration.md](migration.md) §7). Nothing tagged [P], [U] or [S#] is a decision.

## 1. What exists

| | macOS | Android |
|---|---|---|
| Key | P-256 signing; `SecureEnclaveIdentityKey` (CryptoKit blob `TSE1‖SHA256(blob)‖pub‖blob`, Keychain item `p256-secure-enclave-v1`) or `SoftwareIdentityKey` (`p256-signing-v1`) [V] | AndroidKeyStore alias `bridgey.identity.p256.v1`, EC `secp256r1`, `PURPOSE_SIGN\|PURPOSE_VERIFY`, `DIGEST_SHA256` only, TEE, StrongBox not requested [V] |
| API | `MacIdentity.publicKey`, `MacIdentity.sign` (DER ECDSA-SHA256) [V] | `TelunIdentityKey.publicKey()/sign()` (`SHA256withECDSA`) [V] |
| Pin store | `MacTrustRegistry` (one Keychain blob `trusted-devices-v1`, Codable `MacTrustedDevice`), `replacePin` [V] | `AndroidTrustRegistry` over `SharedPreferences`, keys `peer.<id>.<suffix>` [V] |
| Online use today | every reconnect: fresh ECDSA by the identity key over `authTranscript` (`bridgey-auth-v1`, both ephemerals) [V] | same [V] |

Constraints: the Mac key is a CryptoKit blob; the repository contains no `SecKey`, `SecIdentity` or
`SecCertificate` use [V]. The Android key can sign but its parameters (SHA-256 only, no key agreement) cannot
be changed without a new key and a new pin [V]. Pins never change over the network **except through a QR
pairing session with a local Accept** (`replacePin` → `PinWriteResult.replaced`, gated by the QR secret, the QR
signatures and the human Accept; QR §6.4; residual QR-9.15b) [V].

## 2. Requirements

- R1 Existing pins authoritative, no re-pairing (D04, APPROVED).
- R2 Mutual authentication before any application byte (D05, APPROVED).
- R3 No trust on first use; no unauthenticated peer except inside the explicit bootstrap state ([pairing.md](pairing.md)).
- R4 **No weakening of existing authentication** (project constraint, T0 §3). It is measured in §3.
- R5 Identity private keys stay where they are (Secure Enclave / Keystore).
- R6 No new primitive; signatures stay ECDSA P-256 / SHA-256.

## 3. Authentication strength: what "not weaker" means (R1 analysis)

The v1 reconnect needs, **for every session**, a fresh signature by the non-exportable identity key over
material unique to that session. An attacker therefore needs *ongoing* use of the key (live code execution on
the device, relaying) and gains nothing off-device. Call this strength **S-A**. [V: `authTranscript`, `confirm`]

Three ways an attacker can try to keep a credential after a *brief* compromise (one moment of code execution,
a stolen backup, a forensic image):

| Attack | What the attacker obtains | Under S-A (today) |
|---|---|---|
| T-extract: copy a persisted software key | a portable key | not applicable: the identity key is non-exportable [V] |
| T-mint: ask the identity key to sign something that works later | a portable credential | **nothing portable**: each signature covers a transcript with fresh ephemerals of a session that is already over |
| T-live: keep using the device while compromised | relayed sessions | possible while resident; ends when the attacker is gone |

Consequences for the options:

- **I-B (§5)** signs, per session, a value exported from that TLS session. T-mint yields nothing portable; strength = S-A. [P]
- **I-C (§6)** has the identity key sign an X.509 certificate for a leaf key. **T-mint yields a portable credential**:
  an attacker with brief code execution has the identity key sign a certificate for *the attacker's own* key.
  Where the leaf key lives (memory, software, Secure Enclave) does not matter, because the attacker chose it.
  The credential works off-device until the certificate expires. The only bound is the maximum validity the
  verifier accepts (`Vmax`, §6). So **I-C is weaker than S-A by exactly this window**. The earlier claim "as
  strongly authenticated as the last v1 reconnect" (previous `pairing.md` §2) was wrong and is withdrawn.
  A hardware-held leaf prevents T-extract of the leaf only; it does not prevent T-mint. [P, analysis; the T-mint
  step needs no platform behaviour beyond "the identity key signs what the app asks", which `MacIdentity.sign`
  and `AndroidKeystoreIdentityKey.sign` do today [V]]
- **I-A (§4)**, the identity key itself as the TLS key, would keep S-A, but is not available on both platforms.

A statement "equal strength" is made only for I-B. For I-C the document states "S-A bounded by `Vmax`", and
whether the owner accepts that bound is a decision (D17), not a default.

## 4. Option I-A: the identity key directly as the TLS client key — not uniform, not proposed

| Platform | Finding |
|---|---|
| macOS | Network.framework takes a `sec_identity_t` (`sec_protocol_options_set_local_identity`) [V]. A `SecIdentity` needs a `SecKey` in a keychain [D]. No API that exposes the existing CryptoKit Secure Enclave blob as a `SecKey` was found [U, S1]. A new Secure Enclave `SecKey` is a different key and would change the pin (forbidden by D04 without a signed endorsement). A persistent Secure Enclave `SecKey` may need the data-protection keychain and a `keychain-access-groups` entitlement [D]; `macos/Resources/Bridgey.entitlements` has only `automation.apple-events` and `device.audio-input`, and `macos/build-app.sh` falls back to ad-hoc signing when no development identity exists [V]. |
| Android | The identity key is a Keystore EC key; Keystore already holds a self-signed certificate for it (`store.getCertificate(alias)` is used in `AndroidKeystoreIdentityKey.publicKey()`) [V]. Whether platform Conscrypt signs TLS 1.3 `CertificateVerify` with a `DIGEST_SHA256`-only key across vendors is [U, S2]. |

A design where Android presents its identity certificate and the Mac presents something else makes verification
two-path and is not proposed. I-A is recorded as unavailable on macOS until S1; **it does not become an option
because it works on one platform**.

## 5. Option I-B (primary candidate, D17): throw-away TLS certificate plus a per-session identity signature [P]

TLS is established with a **per-launch, in-memory, self-signed leaf certificate** carrying no identity (random
subject). Both sides present one (mutual TLS). The TLS layer authenticates nothing by itself; its verify block
accepts any well-formed certificate (a software-only leaf is fine: its strength is irrelevant because trust does
not rest on it). Authentication is one message each way, inside TLS, before any application data.

```
exp   = TLS exporter("EXPORTER-telun-auth-v1", context = "", 32)            [S3]
spkiD = SHA-256(dialer leaf SPKI)      spkiA = SHA-256(acceptor leaf SPKI)

> **Superseded (2026-12-10):** the exact signed context, the message order and the acceptor rules are now specified in [wire.md](wire.md) (draft 2, §5): length-prefixed fields, the protocol `version`, both TLS leaf hashes **and** both identity-key hashes, exporter. The formula below is the earlier sketch.
ctx(role) = "telun-tls-auth-v1" ‖ 0x00 ‖ role ‖ deviceIdD ‖ 0x00 ‖ deviceIdA ‖ 0x00 ‖ spkiD ‖ spkiA ‖ exp
dialer   → acceptor : tls.auth { deviceId, identityKey, sig = ECDSA_identity(ctx(D)) }     (first bytes on the connection)
acceptor → dialer   : tls.auth { deviceId, identityKey, sig = ECDSA_identity(ctx(A)) }     (only after verifying the dialer's)
each side: deviceId → pin (UUID-value lookup, never key-only); identityKey == pin; signature valid;
           only then is a SecureChannel with peerDeviceId delivered; any failure closes with no reply.
```

Properties (analysis [P]; to be reviewed):
- Strength S-A: each signature binds the live session through `exp` (T-mint yields nothing portable).
- Relay: a TLS-terminating MITM has a different `exp` and different SPKIs on each leg; no signature verifies on the other leg.
- Unknown-key-share and reflection: both deviceIds and both SPKI hashes are signed, and the role byte differs.
- The acceptor discloses nothing before the dialer authenticated: its certificate is a random throw-away; its
  `tls.auth` is sent after the dialer's verified. An anonymous LAN client learns neither deviceId nor identity
  key from the TLS handshake (this also closes the I-C server-certificate disclosure noted in review R14).
- No persistent TLS state: no generation counter, no leaf rotation, no certificate lifecycle, no `leafGeneration` field.
- The identity key signs per session as today; hardware stays in the loop. Signing cost is one ECDSA per connection, as v1.

Costs and dependencies: **[S3]** the exporter must give identical bytes on macOS (`sec_protocol_metadata_create_secret[_with_context]`
[V in SDK headers]) and Android (`SSLSockets.exportKeyingMaterial`, since API 31 [V in `android.jar`/`api-versions.xml`]).
Equality is [U]. A custom message (`tls.auth`) is new custom protocol and needs human cryptographic review.
Application data is gated exactly like `HandshakeGate`: nothing before a verified `tls.auth`. Importing an in-memory leaf identity on macOS
without touching the user keychain is [U, S4].

## 6. Option I-C (fallback, D17): identity-issued leaf certificate [P]

Used only if S3 fails, or if the owner prefers exporter independence and **accepts the §3 bound**.

```
leaf certificate (X.509 v3), signed by the identity key (ecdsa-with-SHA256)
  subject   CN = deviceId (UUID value)
  issuer    carries the identity public key itself (an identity certificate in the chain, or an extension),
            so SHA-256(identity SPKI X9.63) can be compared with a QR "mfp" and with the pin    (review R3)
  validity  notBefore = now − skew; notAfter − notBefore ≤ Vmax (verifier-enforced)               (D27, OPEN)
  extensions basicConstraints CA:false, keyUsage digitalSignature, EKU clientAuth+serverAuth, telun profile label
leaf key  generated per launch, kept in memory (no persisted software key); Secure Enclave / Keystore only if it adds value (D18)
```

Verification (both directions) in the TLS verify block: platform-parse the certificate; take the subject
deviceId; look up the pin by UUID value; **verify the issuer signature with the pinned key over the exact TBS
bytes**; check the profile, `notAfter − notBefore ≤ Vmax`, `now` within validity ± skew; only then deliver the
peer identity. No generation counter. Open implementation problems: byte-exact TBS extraction pre-authentication
(Apple has no public TBS API [D]; a strict-DER reader is likely, fuzzed) [U, S5]; certificate creation on macOS
(no public API [D]; in-memory import [U, S4]); X.509 parsing before authentication is attack surface (test T4);
the server certificate reveals deviceId to an anonymous client (accepted as today's `pairing.answer` disclosure).
Signature contexts: every identity-key signing context begins with an ASCII letter (`bridgey-auth-v1`,
`bridgey-ble-auth-v1`, `bridgey-qr1 …`, `telun-…`), so none can be a valid X.509 TBS (which begins with 0x30);
this is a stated invariant for any future context.

## 7. Direct comparison

| | I-B | I-C |
|---|---|---|
| Strength vs v1 | equal (S-A) [P] | S-A bounded by `Vmax` (mint-and-leave) [P] |
| Exporter dependency | yes, hard [S3] | none |
| New custom message | `tls.auth` | none (certificate profile instead) |
| X.509 issuance and pre-auth parsing | none (TLS leaf is throw-away) | required both platforms [S4,S5] |
| Persistent TLS state | none | none (per-launch leaf) |
| Anonymous client learns identity | no | yes (server certificate) |
| Pairing bootstrap | fits ([pairing.md](pairing.md) §3) | needs identity key in chain |
| Open decision | D19 (exporter policy) | D27 (`Vmax`) |

Recommendation [P]: **I-B**, because project constraint R4 forbids weakening and I-B is the only option here
that meets it. The earlier preference for I-C came from treating the exporter as an optional extra; that is no longer
true for the primary path, which changes the earlier position that the exporter "is not a prerequisite for
deploying TLS". That position and R4 cannot both hold for the primary path: the owner chooses (D19). If S3 fails,
the owner chooses between I-C with an accepted `Vmax` and not weakening (staying on v1 for the affected pairs).

## 8. Noise identity binding for BLE [P]

Unchanged in principle (X25519 handshake, P-256 identity signs, APPROVED D11) and revised for review R2. The
full pattern, admission and message order are in [architecture.md](architecture.md) §7; the identity rules are:
the initiator's identity and signature are sent in message 3 and verified before the responder reveals its own
identity or performs a Keystore/Secure Enclave signature; the responder's identity and signature are the first
transport message after that, signed over the **final** handshake hash (Noise §11.2); the deviceId in the
payload must be the owner of the pinned key (lookup by deviceId and UUID value, never by key alone); the
signature context `telun-noise-auth-v1` begins with a letter (§6 invariant).

## 9. Lifecycle

| Event | Behaviour [P] |
|---|---|
| First pairing | QR bootstrap writes the pin with `replacePin` (compare-and-set). Nothing else is stored for TLS under I-B. |
| Existing pair, first TLS | Nothing to enrol: both pins exist; each device only starts using `tls.auth` with its existing identity key. No re-pairing, no scan. |
| Leaf | I-B: random per-launch certificate, discarded at exit. I-C: per-launch leaf, validity ≤ `Vmax`. |
| Identity lost / unreadable | unchanged (`MacIdentity.Status` `.lost/.unreadable/.conflict`; `IdentityLifecycle` `LOST`): the device presents nothing; repair is the user's Reset identity and a QR repair. |
| Reset identity (self) | new key, new pin; every peer sees a pinned-key mismatch → `.blocked` until QR repair; QR repair resets transport state ([migration.md](migration.md) §5, [remediation.md](remediation.md) R6). |
| Forget / revoke | local deletion of the pin **and every piece of transport state for that device**, close of all connections, deletion of the BLE admission key; no CRL (local-first). Revocation is local and one-sided until the other peer also forgets. |
| Peer reports it forgot us | an unauthenticated hint only (TLS alert or `paired:false` hint): shown as a local note, never auto-forgets, never changes state; a local deny-list prevents prompt loops. |
| Compromised device | no remote revocation exists; the user forgets it on the peer. Under I-C an already-minted credential lives until `Vmax`. |
