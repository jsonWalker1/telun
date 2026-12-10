# QR Pairing v1: the state of the code

Date: 2026-12-05. Method: reading source and `docs/QR_PAIRING_V1.md` (revision 6). Nothing was run,
built or tested. Line numbers are from the working tree at the time of reading and can drift.

Commits that introduced the implementation (git log of the QR files): `4616e77` (phase 1 crypto core
and vectors), `dcd4907` (phase 2: Mac responder, Android scanner, recovery), `2b8d249` (legacy new
pairing removed, review 7 fixes). The QR files had no uncommitted changes at the time of reading.

## 1. Summary

| Question | Answer | Label |
|---|---|---|
| Is the documented design implemented? | Yes, in both platforms, with a shared test-vector file and an independent Python reference | VERIFIED (files exist), DOCUMENTED (HW result "S23 to M4 passed") |
| What does the QR contain? | `pid` (16 B), `ps` (32 B), `mid` (16 B), `mfp` (32 B) | VERIFIED |
| Is `ps` sent over the network? | No. It keys a binder and MACs. It is not part of any message | VERIFIED |
| Is there TLS? | No. Plain TCP, newline-delimited JSON, port 42458 | VERIFIED (`Pairing.swift`, `PairingCoordinator.kt`) |
| What is `mfp`? | SHA-256 of the Mac identity key as a 65-byte X9.63 point, not of a DER SPKI | VERIFIED (`QrPairingResponder.swift:209`) |
| Is the QR single-use and time-limited? | Single use from the first valid M1; 120 s; invalid on sleep and lock; offer in memory only | VERIFIED for lifetime, lock and in-memory; DOCUMENTED for sleep/lock delivery |
| Where do pins live? | Mac: Keychain (`dev.bridgey.mac.trust`, `trusted-devices-v1`). Android: app-private SharedPreferences `bridgey.trust` | VERIFIED |

## 2. QR payload

### 2.1 Generation and serialization

- Mac: `QrPairingResponder.start(mode:)` (`QrPairingResponder.swift:205`). It calls `reset()`, loads the
  identity key, draws `pid` (16 bytes) and `ps` (32 bytes) with `SecRandomCopyBytes`
  (`secureRandom`, line 183; an error returns nil, so no fallback), takes `mid` from the Mac deviceId
  UUID, and computes `mfp = SHA256(key)` where `key` is the identity key closure value (line 209).
  VERIFIED.
- The string: `bridgey://pair?v=1&p=<pid>&s=<ps>&m=<mid>&f=<mfp>`, base64url without padding
  (`QrPairingV1.swift:29`). VERIFIED.
- The QR image is generated with `CIQRCodeGenerator` and shown in `QrPairingWindow.swift`. DOCUMENTED
  (spec section 3.2); not read in detail.

### 2.2 Parsing

- `QrPairingV1.scan` (`QrPairingV1.swift:44`): fixed prefix `bridgey://pair?v=`, fixed key order
  `p`, `s`, `m`, `f`, exact decoded sizes 16/32/16/32, canonical re-encoding check (`decodeBase64URL`,
  line 352), no URI library, no percent-decoding. A different version digit gives `newerVersion`.
  VERIFIED. The Android mirror is `QrPairingV1.kt`; assumed the same (INFERRED from the shared
  vectors, not read line by line).
- The scanner is the app's own camera scanner with ZXing Java core 3.5.3 (`android/app/build.gradle.kts`
  line 110). VERIFIED. The claim that no intent filter or share path reaches the parser is DOCUMENTED
  (spec N7, section 9.9).

### 2.3 Entropy and lifetime of `ps`

- `ps` is 32 random bytes: 256 bits. VERIFIED.
- Lifetime: `offerLifetime = 120` seconds (`QrPairingResponder.swift:144`), measured with
  `clock_gettime_nsec_np(CLOCK_MONOTONIC)` (line 181). On Darwin that clock keeps counting during sleep
  (DOCUMENTED in the code comment and in `clock_gettime(3)`); spec open question OQ-14 says this is
  still to be confirmed on hardware. UNKNOWN on the target machine.
- The offer keeps only the derived `EarlySecret` (`es`, `binderKey`, `binderFinishedKey`), not the raw
  `ps` (`Offer`, line 117). But `Phase.showing(uri:)` holds the URI that contains `ps` for as long as
  the window shows it. VERIFIED. Zeroization is best effort (spec 9.8).

### 2.4 Consumption and replay

- The first M1 that passes the binder moves the offer to LOCKED (`receiveInit`, lines 252 to 306).
  After that `reject: busy` is returned (line 262). The offer is never reused, whatever the outcome
  (`end()` clears `offer` and `handshake`, line 439). VERIFIED.
- Wrong binders: counted, five invalidate the offer (`maxBadBinders = 5`, lines 148 and 268 to 271).
  VERIFIED.
- Unknown `pid`: `reject: expired_or_unknown` before any LOCKED check, so a probe cannot learn that a
  pairing is in progress (line 260). VERIFIED.
- Atomicity of "check and lock": the responder is a plain class without its own lock; the spec says
  the caller runs it on the main queue. INFERRED (the coordinator was not read for this).

## 3. The handshake that actually runs

Messages (`QrPairingV1.swift:367`, `QrPairingMessage`): `qrpair.init`, `.resp`, `.mac_auth`,
`.phone_auth`, `.done` (twice), `.reject`. VERIFIED.

| Step | What | Where |
|---|---|---|
| M1 phone to Mac | `pid`, ephemeral P-256 key `eP`, nonce, binder = HMAC keyed from `ps` over the context and `eP`, `nP` | `EarlySecret.binder` (`QrPairingV1.swift:153`) |
| M2 Mac to phone | `eM`, `nM` | `receiveInit` |
| M3 Mac to phone | one AES-256-GCM record: Mac deviceId, name, identity key, ECDSA signature over the transcript, Finished MAC | `receiveInit` lines 289 to 299 |
| M4 phone to Mac | the same for the phone, plus `platform = "android"` | `receive`, `.awaitPhoneAuth` |
| M5, M6 | Done MACs | `accept()`, `.awaitDone` |
| After M6 | pin write (compare-and-set), then the v1 session continues with `session_key` and `session_id` derived from the master secret | `pinWritten`; hand-over per spec section 5.5 |

Key schedule: `ES = HKDF-Extract(0, ps)`; `Z` = x-coordinate of ECDH; `HS`; per-direction handshake keys;
`MS`; check code; `session_key`; `session_id` (`QrPairingV1.swift:123` to `199`). Labels use the prefix
`bridgey-qr1 `. VERIFIED.

Validation order on M1 follows the spec (section 6.3) exactly, as read in `receiveInit`. VERIFIED.

Point validation: `hasValidPointEncoding` checks length 65, prefix `0x04` and both coordinates below the
field prime on the Mac (`QrPairingV1.swift:255`); the curve equation is left to CryptoKit. VERIFIED.
The Android check is said to be explicit (DOCUMENTED, spec OQ-6); not read.

Strict decoding: printable ASCII only, exact keys, canonical base64, size ranges
(`StrictJSON`, `QrPairingMessage.decode`). VERIFIED.

## 4. Identity of the Mac

- `mfp` identifies the Mac's long-term P-256 public key (not the device, not a certificate).
- The phone checks `SHA-256(IK_M) == mfp`, the `SIG_M` signature over the transcript and `FIN_M`
  (spec section 4.3). DOCUMENTED; the Mac side that builds M3 is VERIFIED.
- Before signing M3 the Mac recomputes the hash of its current key and fails if it differs from the
  QR's `mfp` (`receiveInit` line 285). VERIFIED.

## 5. Identity of the phone

- The phone has no prior credential. It proves knowledge of `ps` (binder, `FIN_P`) and possession of
  its identity key (`SIG_P`). It is authenticated to the Mac as "whoever held the QR", then the Mac
  user accepts (trust on first use plus a human step). VERIFIED in `receive(.awaitPhoneAuth)`.
- The phone's identity key must be a valid P-256 point and not the Mac's own id; `platform` must be
  `android`. VERIFIED (`parseAuthentication`, `receive`).

## 6. Trust Registry

### 6.1 Mac

- `MacTrustRegistry` (`MacTrustRegistry.swift`). Records are JSON under Keychain service
  `dev.bridgey.mac.trust`, account `trusted-devices-v1`. VERIFIED (lines 44 and 45).
- Accessibility is `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (line 200). VERIFIED.
- `replacePin(deviceID:expected:identityKey:name:verifiedPlatform:at:)` (line 75) is a compare-and-set
  keyed by UUID value; it rolls the in-memory state back when the Keychain write fails; results are
  `created`, `refreshed`, `replaced`, `failed`. VERIFIED.
- A replacement keeps the stored name and builds a new record, so old metadata disappears; the device
  state reset is the caller's job (`resetDeviceState`). VERIFIED.
- The registry stores the full identity key (base64 of the X9.63 point), not a hash.

### 6.2 Android

- `AndroidTrustRegistry` over SharedPreferences `bridgey.trust`, mode private
  (`PairingCoordinator.kt:586`, `DeviceCore.kt:100`). VERIFIED. The values are not encrypted and not
  hardware-protected; the manifest has `allowBackup="false"` (`AndroidManifest.xml:93`), so a cloud
  backup does not copy them. VERIFIED.
- `replacePin` (`DeviceCore.kt:149`) runs under `@Synchronized`, is called under `trustLock`
  (`PairingCoordinator.kt:4680`) and uses `commit()` and checks the result. VERIFIED.
- The legacy `save()` and `remove()` use `apply()` (lines 108 to 136). See section 8, finding F-1.

## 7. Forget and revocation

- Mac: `PairingCoordinator.forget(deviceID:)` (`Pairing.swift:1024`): ends a repair offer for that
  target, removes the pin, resets per-device state, ends the session, no reconnect. VERIFIED.
- Android: `PairingCoordinator.forget` (`PairingCoordinator.kt:1308`): cancels a repair scan for that
  target, removes the pin under `trustLock`, resets state, ends the session. VERIFIED.
- There is no signalled revocation. Each side forgets locally; the other side learns through marks
  such as `forgottenThere` after a reconnect (DOCUMENTED, spec 6.4). With TLS a missing pin simply
  fails the handshake. INFERRED.

## 8. Differences, risks and observations

| # | Observation | Label |
|---|---|---|
| F-1 | Android `AndroidTrustRegistry.remove` uses `SharedPreferences.apply()`. The in-memory value changes at once, but the disk write is asynchronous. If the process dies right after a Forget, the pin could come back on the next start. The QR write path uses `commit()`; Forget does not. Relevant to revocation | INFERRED from `DeviceCore.kt:130` to `136` and `apply()` semantics |
| F-2 | The documentation describes Mac to Mac as "no new pairing" and says QR builds remove legacy new pairing. Not re-verified here | DOCUMENTED |
| F-3 | `docs/protocol.md` still speaks of "TLS WebSocket" and a six-digit code in places. The code uses plain TCP and QR for new pairing. The spec itself lists this (section 14, item 2). Do not use `protocol.md` as a source for pairing | DOCUMENTED (spec) and VERIFIED (code) |
| F-4 | The Mac identity key is a CryptoKit Secure Enclave blob with a magic header `TSE1`, a SHA-256 checksum, the public key and the opaque data representation (`IdentityKey.swift:60` to `105`). Access control: `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` with `.privateKeyUsage`. It is not a Keychain `SecKey` | VERIFIED |
| F-5 | The Android identity key is in AndroidKeyStore under alias `bridgey.identity.p256.v1`, purposes SIGN and VERIFY, digest SHA-256, curve secp256r1, no StrongBox flag set in the generator (`IdentityKey.kt:139` to `148`). `securityLevel()` reports what the device gives | VERIFIED |
| F-6 | `Phase.showing(uri:)` keeps `ps` in the view model for the whole offer. Any logging of that value would leak the secret; spec rule N10 forbids it | VERIFIED (existence), DOCUMENTED (rule) |
| F-7 | The check code and the "click Accept on the phone" variant B weaken the A3 race defence to a human glance (spec 9.5, 13). This is an owner decision, kept | DOCUMENTED |
| F-8 | The responder's step timeouts (15 s, 120 s, 130 s) are VERIFIED (`QrPairingResponder.swift:145` to `147`). The connection-admission caps and the wiring of timers and sleep/lock notifications live in `PairingCoordinator` and were not reviewed here (sleep and lock observers exist at `Pairing.swift:3064` to `3071`) | VERIFIED (timers), UNKNOWN (wiring) |

## 9. Gaps in what this research could check

- The Android initiator and `PairingCoordinator.kt` were read only at the pin-write and Forget sites,
  not end to end.
- Hardware results (S23 to M4) are as reported in the spec; not reproducible from the source.
- Whether the in-flight state survives an app restart: the offer is in memory only (VERIFIED for the
  Mac), so a restart ends it. The phone side is DOCUMENTED the same way.
- The Python reference and `protocol/test-vectors/qr-pairing-v1.json` exist (VERIFIED by listing);
  their content was not read.
