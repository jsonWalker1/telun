# QR Pairing v1: factual baseline analysis

Date: 2026-12-05. Read-only analysis. **Nothing was built, run or tested; no code, existing document,
Trust Registry, configuration or git state was changed.** One small read-only Python call parsed the key
names of the vector JSON file.

This report completes the V1 analysis that [CURRENT_STATE_V1.md](CURRENT_STATE_V1.md) left partly open.
It makes **no V2 decision**: it does not choose variant A or B, R1 or R2, and does not propose protocol
changes. Where a V2 document is referenced, it is only to say what the finding changes about an
earlier statement.

## Labels

| Label | Meaning here |
|---|---|
| VERIFIED | confirmed by reading the named source or test code (not by running it) |
| INFERRED | a conclusion drawn from VERIFIED code; the reasoning is stated |
| UNKNOWN | cannot be established from the sources available; what would settle it is stated |

"VERIFIED" never means "observed running". Test files were read but **not executed**, so whether any
test currently passes is UNKNOWN.

Severity (for findings): High, Medium, Low, Info. It is my judgement of impact on the stated attacker
model and is not a decision.

Line numbers are from the working tree at the time of reading (branch `feature/multi-mac-attention`;
the QR files themselves had no uncommitted changes) and can drift.

## 1. Files inspected

Android: `PairingCoordinator.kt` (QR region 4433 to 4732, `completeIfConfirmed` 4360 to 4431, `forget`
1300 to 1345, constants 5197 to 5203; the other ~5,000 lines were **not** read), `QrPairingInitiator.kt`
(full), `QrPairingPhone.kt` (full), `QrPairingScreen.kt` (120 to 206 plus a keyword scan),
`QrPairingNotifications.kt` (keyword scan), `QrPairingV1.kt` (scan, items, context, parts),
`DeviceCore.kt` (100 to 260), `IdentityKey.kt` (95 to 175), `AndroidManifest.xml` (keyword scan),
`Reliability.kt:11`.

macOS: `QrPairingV1.swift` (full), `QrPairingResponder.swift` (full), `QrPairingWindow.swift` (1 to 60 plus
keyword scan), `Pairing.swift` (1020 to 1050, 2815 to 3095, 6549 to 6751), `MacTrustRegistry.swift`
(1 to 230), `IdentityKey.swift` (60 to 135), `DeviceCore.swift:146 to 163`, `Reliability.swift:4`.

Protocol and tests: `docs/QR_PAIRING_V1.md` (1 to 1067), `protocol/test-vectors/qr-pairing-v1.json`
(structure), `protocol/tools/qr_pairing_v1_reference.py` (header), test names in
`QrPairingV1Tests.swift`, `QrPairingResponderTests.swift`, `QrPairingCopyTests.swift`,
`QrPairingV1Test.kt`, `QrPairingInitiatorTest.kt`, `QrPairingPhase2Test.kt`, plus keyword scans of
`IdentityTrustTests.swift` and the test directories.

## 2. The actual v1 pairing sequence

Roles: the Mac is the responder; the phone is the initiator. Transport: the same TCP listener and port
(42458) as ordinary sessions; there is no separate pairing listener (VERIFIED, `receiveQr`,
`Pairing.swift:2920`: an incoming session in mode `none` is handed to the responder when its first
message is `qrpair.init`).

### 2.1 Mac, step by step

| # | Step | Code |
|---|---|---|
| 1 | The user opens "Pair New Phone" or "Re-pair device". `showQrPairingWindow` calls `startQrPairing`, which first calls `qrInvalidate(.cancelled)` for any earlier offer | `Pairing.swift:2839`, `2868` |
| 2 | Repair is allowed only if `registry.isRepairablePhone(id)` (pin has `verifiedPlatform == "android"`) | `Pairing.swift:2872`, `DeviceCore.swift:158` |
| 3 | The identity must be available (`recoveryReason == nil`, `reloadIfUnavailable()`) and `qrResponder.start(mode:)` must succeed | `Pairing.swift:2881` |
| 4 | `start`: `reset()`, read the identity key, `pid` 16 B and `ps` 32 B from `SecRandomCopyBytes`, `mid`, `mfp = SHA-256(identity key)`, build the URI, phase `showing(uri, expiresAt = now + 120)` | `QrPairingResponder.swift:205` |
| 5 | The window renders the URI with `CIQRCodeGenerator`, correction level M, quiet zone 4 | `QrPairingWindow.swift:222` to `246` |
| 6 | The coordinator schedules a tick at the offer deadline | `Pairing.swift:3016` |
| 7 | An incoming connection sends M1. `receiveQr` checks the session may start a QR handshake (`acceptsInit`: not in QR mode, not locally initiated, not identified, no key) | `Pairing.swift:2925`, `QrPairingResponder.swift:465` |
| 8 | `receiveInit`: offer exists and not expired; `pid` constant-time; not locked; point valid; binder constant-time (5 failures invalidate); LOCK; generate `eM`, `nM`; derive keys; check identity still equals `mfp`; build and sign `ID_M`; seal M3; reply M2 + M3. Phase `connecting` | `QrPairingResponder.swift:252` to `309` |
| 9 | The coordinator sets `current.qrMode = true`, replaces the session id with `hsid`, cancels the generic timer, records `offer_locked` | `Pairing.swift:2931` to `2937` |
| 10 | M4: decrypt, strict parse, signature, Finished, not own id, mode rules (`new`: pinned device with another key or another UUID spelling fails; `repair`: only the target). Compute `TH4`, the pending write and the check code. Phase `confirm` | `QrPairingResponder.swift:316` to `363` |
| 11 | The window comes forward; the user accepts (`accept()` sends M5, phase `finishing`) or declines (reject `declined`, close) | `Pairing.swift:2890`, `3050` |
| 12 | M6: verify `DONE_P`; reply `.write(...)` | `QrPairingResponder.swift:364` to `370` |
| 13 | `completeQrPairing`: `registry.replacePin` (compare-and-set); `pinWritten`; end other sessions of the device; on `replaced` run `resetDeviceState`; mark the session `qrPaired`, install `session_id` and `session_key`, identify and complete | `Pairing.swift:2972` to `3014` |
| 14 | Per v1 §7.2 the Mac then sends `features.update` as the first message of the v1 session | spec; the send itself is in the completion path (not read) |

### 2.2 Phone, step by step

| # | Step | Code |
|---|---|---|
| 1 | "Scan pairing code" or "Re-pair Mac": `startQrScan` cancels any earlier attempt, requires an identity, sets the mode (`New`, or `Repair` from a locally stored pin), state `Scanning` | `PairingCoordinator.kt:4457` |
| 2 | The camera analyser feeds every decoded text to `onQrScanned` | `QrPairingScreen.kt:171` |
| 3 | `onQrScanned`: only in state `Scanning`, claims the scan with a compare-and-set, parses with `QrPairingV1.scan` (not-Bridgey or newer version leads to a re-scan hint) | `PairingCoordinator.kt:4479` |
| 4 | Build the initiator with the identity public key and a sign callback; `precheck()` (no network): mode `new` with a pinned Mac of another key or another UUID spelling gives "already paired"; mode `repair` with another Mac's code gives a hint | `QrPairingInitiator.kt:93` |
| 5 | State `Connecting`; `runQrHandshake` computes M1 first, then resolves the Mac through discovery (15 s), connects (15 s), sends M1 | `PairingCoordinator.kt:4547` to `4566` |
| 6 | Read lines with an absolute per-step deadline on the elapsed-realtime clock; decode strictly; feed the initiator | `4572` to `4578` |
| 7 | M2: ECDH (point validated), transcript, keys | `QrPairingInitiator.kt:136` |
| 8 | M3: open, parse, check `ID_M` equals `mid` by value, `SHA-256(IK_M) == mfp`, `SIG_M`, `FIN_M`; build and sign `ID_P`; seal M4; state `CheckCode`; send M4; deadline 130 s | `QrPairingInitiator.kt:164` to `197`, `PairingCoordinator.kt:4584` |
| 9 | M5: verify `DONE_M`; compute the pin write (`new`: pin or absent; `repair`: replaces if the key differs) | `QrPairingInitiator.kt:199` |
| 10 | If the write replaces a key: state `ConfirmReplace`; a watcher ends the wait if the Mac sends or closes; 120 s | `PairingCoordinator.kt:4592` to `4615` |
| 11 | `writeQrPin`: `replacePin` under `trustLock`; end older sessions of that Mac; reset on replacement. On failure: "Couldn't save the pairing" | `4617`, `4678` |
| 12 | Send M6; state `Finishing`; hand the socket to `handle(...)` with `qr = handOver()` | `4618` to `4624` |
| 13 | `continueQrSession`: end other sessions, install `session_id` and `session_key`, identify, mark confirmed; a 15 s timer closes the session if it is not CONNECTED | `4702` to `4729` |
| 14 | `completeIfConfirmed`: under `trustLock` require that the pin still evaluates as trusted (a Forget during Finishing wins); mark connected; send the phone's `features.update`; state `Paired` | `4389` to `4428` |

## 3. State machines (as implemented)

### 3.1 Mac

Source of truth: `QrPairingResponder.Phase` and the transitions in `receiveInit`, `receive`, `accept`,
`decline`, `invalidate`, `tick`, `pinWritten` (VERIFIED).

| Phase | Entered by | Left by |
|---|---|---|
| `idle` | `reset()`, window closed | `start` |
| `showing(uri, expiresAt)` | `start` | first valid M1 (to `connecting`); `end(...)` on expiry, cancel, sleep, lock, identity change, target forgotten, 5 bad binders |
| `connecting` | M1 accepted | M4 verified (to `confirm`); any failure, timeout (15 s), session closed (to `ended`) |
| `confirm(Prompt)` | M4 verified | accept (to `finishing`); decline; 120 s; invalidation |
| `finishing` | `accept()` | M6 verified (the coordinator writes the pin, then `paired`); 130 s; any failure |
| `paired(name)` | `pinWritten(.created/.refreshed/.replaced)` | window closed (to `idle`) |
| `ended(Outcome)` | many | window closed or "New Code" |

Outcomes: `expired, cancelled, sleep, screenLocked, tooManyAttempts, identityChanged, targetForgotten,
declined, failed, timedOut, alreadyPaired, otherPhone, saveFailed`.

Closing the window is Cancel: `windowWillClose` calls `closeQrPairing` (VERIFIED,
`QrPairingWindow.swift:34`). A `showing` offer survives only while the object exists; nothing is persisted.

### 3.2 Android

`QrPhoneState`: `Idle, Scanning, Connecting, CheckCode, ConfirmReplace, Finishing, Paired, Failed(outcome)`
and the initiator's internal `NEW, AWAIT_RESP, AWAIT_MAC_AUTH, AWAIT_DONE, DONE, FAILED` (VERIFIED).

| State | Event | Next |
|---|---|---|
| Idle | `startQrScan` | Scanning (or Failed(IDENTITY_UNAVAILABLE)) |
| Scanning | not-Bridgey, newer version, other Mac | Scanning with a hint, after a 1.5 s delay before the next claim |
| Scanning | valid code, precheck ok | Connecting |
| Scanning | already paired | Failed(ALREADY_PAIRED) |
| Connecting | no endpoint (15 s) or connect failure | Failed(CANT_FIND) |
| Connecting | M3 verified, M4 sent | CheckCode |
| CheckCode | M5 verified, pin write is not a replacement | pin written, M6 sent, Finishing |
| CheckCode | M5 verified, replacement | ConfirmReplace |
| ConfirmReplace | user confirms | pin written, M6 sent, Finishing |
| ConfirmReplace | cancel, 120 s, Mac closes or speaks | Failed(CANCELLED or STOPPED) |
| Finishing | Mac's `features.update` accepted and the pin is still trusted | Paired |
| Finishing | 15 s without CONNECTED, or Forget during Finishing | Failed(DIDNT_FINISH) |
| any | Cancel, new scan | `cancelQr` increments the generation, closes the socket, cancels the job; stale callbacks are ignored by the generation check |

## 4. Cryptographic operations and exchanged data

The byte-level definitions in `CURRENT_STATE_V1.md` §3 and `docs/QR_PAIRING_V1.md` §3 to §5 match the
Mac code as read (VERIFIED for `QrPairingV1.swift`, `QrPairingResponder.swift`; the Android initiator
uses the same function names and the same item order, VERIFIED for `QrPairingInitiator.kt`, with
`QrPairingV1.kt` read only for scan, items and context).

Summary of what flows (all VERIFIED unless marked):

| Message | Direction | Plain or encrypted | Contents |
|---|---|---|---|
| QR | Mac screen to camera | optical | `pid`, `ps`, `mid`, `mfp` |
| M1 `qrpair.init` | phone to Mac | plaintext JSON line | `sessionId = hsid`, `v = 1`, `pid`, `eP`, `nP`, `binder` |
| M2 `qrpair.resp` | Mac to phone | plaintext | `eM`, `nM` |
| M3 `qrpair.mac_auth` | Mac to phone | AES-256-GCM, 1 record | Mac deviceId string, name, `IK_M`, `SIG_M`, `FIN_M` |
| M4 `qrpair.phone_auth` | phone to Mac | AES-256-GCM, 1 record | phone deviceId (lowercase), name, `IK_P`, `platform = android`, `SIG_P`, `FIN_P` |
| M5, M6 `qrpair.done` | both | plaintext MAC | `DONE_M`, `DONE_P` |
| `qrpair.reject` | Mac to phone | plaintext, unauthenticated | reason |

Operations: HKDF-style `Expand-Label` with the prefix `bridgey-qr1 `; ECDH P-256; ECDSA P-256 SHA-256
(DER); HMAC-SHA-256 for binder, Finished and Done; AES-256-GCM with AAD
`"bridgey-qr1 mac_auth" || pid` and `"bridgey-qr1 phone_auth" || pid`; SHA-256 transcripts over a TLV
context. Each direction key seals exactly one record (`OneShotSealer`, VERIFIED, and tested). The
v1 session key and id are derived from the master secret and become the session's `pairingKey` and
`id` (VERIFIED on both sides: `Pairing.swift:2999` to `3001`, `PairingCoordinator.kt:4706` to `4707`).

No TLS is involved: the traffic is plain TCP (VERIFIED: `Socket` on Android, `NWConnection` on the
Mac in the existing coordinator; the QR code adds no TLS).

## 5. Trust establishment and failure behaviour

### 5.1 What creates a pin

| Side | When | How |
|---|---|---|
| Phone | after M5 is verified, before M6 is sent | `registry.replacePin(...)` under `trustLock`, `commit()` result checked (`DeviceCore.kt:149` to `170`, `PairingCoordinator.kt:4678`) |
| Mac | after M6 is verified and in the same main-queue step as ending other sessions | `MacTrustRegistry.replacePin` with rollback on a failed Keychain write (`MacTrustRegistry.swift:75` to `107`, `Pairing.swift:2972`) |

Both are compare-and-set against the state observed earlier; both look the device up by UUID value.
Both tests exist for the registry level (`replacePinCreatesRefreshesAndReplacesByCompareAndSet`, Mac
responder tests). VERIFIED.

### 5.2 Failure matrix

| Event | Mac result | Phone result | Persistent state | Label |
|---|---|---|---|---|
| Wrong `ps` | M1 binder fails, `reject failed`, close, counted | "Pairing stopped" | none | VERIFIED |
| Unknown `pid` | `reject expired_or_unknown`, not counted | "This code has expired" | none | VERIFIED |
| Expired or busy | reject | outcome EXPIRED or BUSY | none | VERIFIED |
| Mac identity changed after the QR was made | `end(.identityChanged)`, `reject failed` | "Pairing stopped" | none | VERIFIED |
| `SIG_M` or `mfp` wrong | n/a | WRONG_MAC | none | VERIFIED |
| Phone write fails (`commit()` false) | waits, times out (15 s or 130 s) | "Couldn't save the pairing" | none on either | VERIFIED (`aFailedCommitIsAFailedWrite`) |
| User declines on the Mac | `reject declined` | "declined" | none | VERIFIED |
| M6 lost or phone vanishes after writing | Mac times out, never writes | has pin | **phone has a pin, Mac does not** | VERIFIED order; consequence documented in v1 §6.4 |
| Mac write fails | `saveFailed`, `reject failed` | Finishing then DIDNT_FINISH | **phone has the pin; Mac does not** | VERIFIED |
| First v1 message (`features.update`) never arrives | n/a | `QR_FINISHING_MILLIS` 15 s then close, state DIDNT_FINISH | **pin stays on the phone; no rollback** | VERIFIED (`PairingCoordinator.kt:4721` to `4727`, `3042`) |
| Forget of the Mac on the phone during Finishing | n/a | `completeIfConfirmed` finds no trusted pin, closes | pin removed (the Forget wins) | VERIFIED (`4389` to `4398`) |
| Forget of the target on the Mac while its repair offer lives | offer ended, locked session gets reject then close | stopped | none | VERIFIED (`deviceForgotten`) |

"What happens when the first authenticated connection fails": on the phone the pin written before M6
**is not rolled back**; the phone shows "didn't finish pairing" and the user pairs again; the
Mac's legacy refusal of a phone without a pin means an ordinary reconnect fails until then
(INFERRED from the spec §8.2; not exercised here).

## 6. Sensitive data lifecycle

| Value | Where it lives | Until | Zeroized? | Label |
|---|---|---|---|---|
| `ps` (Mac) | generated in `start`; the raw bytes are used to build `Payload` and `EarlySecret`, then not stored raw; the URI string (which contains `ps`) is held in `Phase.showing(uri:)` and `@Published qrPhase` | until the phase changes (expiry, lock, cancel, window closed: `end()` and `reset()` replace the phase) | no explicit wiping anywhere in the QR files | VERIFIED |
| `es`, `binderKey`, `binderFinishedKey` (Mac) | `Offer.early` | `end()`, `pinWritten`, `reset()` set `offer = nil` | no wiping; Swift `Data` copies may remain | VERIFIED (no wiping), INFERRED (copies) |
| Handshake keys, `master`, `sessionKey` (Mac) | `Handshake` struct | until `handshake = nil` | no wiping; `sessionKey` is deliberately copied into `Session.pairingKey` for the v1 session | VERIFIED |
| Ephemeral private key `eM` (Mac) | a local in `receiveInit` | function exit | n/a; not stored | VERIFIED |
| `ps` (phone) | `QrPairingV1.Payload` inside `QrPairingInitiator` and the `EarlySecret`; the scanned string `raw` is a local in `onQrScanned` | until the initiator is garbage-collected after the handshake coroutine ends | no wiping (`ByteArray`) | VERIFIED (no wiping), INFERRED (retention until GC) |
| Ephemeral key pair, nonces, `keys`, `th4` (phone) | initiator fields | same | no wiping | VERIFIED |
| Check code | state objects `CheckCode(code)`, `ConfirmReplace(code)`, `Prompt.checkCode` | until the state changes | n/a | VERIFIED |
| Notifications | `QrPairingNotifications` and Mac `qrNotify` | never contain the code or QR values; Android visibility is private | n/a | VERIFIED (`QrPairingNotifications.kt` text; tests `notificationsNeverCarryTheCode`, `testBannersNeverCarryTheCode`) |
| Logs | Android: `Log.w/i` lines carry fixed text only; diagnostics record `scan_started`, `failed`, `pin_written` with a short outcome. Mac: `offer_created`, `offer_locked` (session pseudonym), `offer_invalid`, `paired` (peer id), `failed` | persists in diagnostics | n/a | VERIFIED for the sites read; whether `peer:` is pseudonymized by the diagnostics layer is UNKNOWN |
| Camera frames | processed in memory by ZXing; the QR text is returned to `onQrScanned`; failures are swallowed with `runCatching{}.getOrNull()` (no message logged) | per frame | n/a | VERIFIED |

After the Mac offer expires, the QR image is gone: the phase becomes `ended(.expired)`, which carries
no URI (VERIFIED, `Phase`). A closed window calls `closeQrPairing`, which resets to `idle`.
Whether copies of the URI remain in the SwiftUI render tree, `CIImage`/`NSImage` buffers or the
process heap after that cannot be established from source: UNKNOWN.

## 7. Documentation versus implementation

| # | Documented | Found | Label |
|---|---|---|---|
| D-1 | Offer lifetime 120 s, 5 bad binders, step timers 15/120/130 s | match (`QrPairingResponder.swift:144` to `148`) | VERIFIED |
| D-2 | Validation order of §6.3 | match (`receiveInit`) | VERIFIED |
| D-3 | Sleep-aware clock | code uses `clock_gettime_nsec_np(CLOCK_MONOTONIC)`; the claim about Darwin's behaviour is from the code comment and the man page, not observed | VERIFIED (code), UNKNOWN (behaviour on the target Mac; v1 OQ-14) |
| D-4 | Sleep, screen sleep, screen lock invalidate the offer | observers exist (`Pairing.swift:3062` to `3073`); delivery of `com.apple.screenIsLocked` is not verified | VERIFIED (observers), UNKNOWN (delivery; v1 OQ-13) |
| D-5 | Only the in-app camera scanner reaches the parser; no intent filter | no `scheme`, `ACTION_VIEW` or `BROWSABLE` in `AndroidManifest.xml` (keyword scan); the only caller of `onQrScanned` read is the camera analyser | VERIFIED for the sites read; a complete search of all callers was not done |
| D-6 | Android pin write uses `commit()` and checks it | VERIFIED (`DeviceCore.kt:167`) | VERIFIED |
| D-7 | Forget removes the pin and ends sessions | VERIFIED on both platforms, but the durability and error handling differ (section 9, B-01, B-02) | VERIFIED |
| D-8 | "Secure Enclave for the Mac identity: implemented for new identities" (v1 OQ-12) | true only when `SecureEnclave.isAvailable` at creation; existing software identities are kept and never migrated; no software fallback when the enclave is available but fails (section 8) | VERIFIED |
| D-9 | Phone's QR scan: nothing retains the code | the initiator keeps the payload (`ps`) until the object is collected | VERIFIED (field `payload`), INFERRED (GC timing) |
| D-10 | `docs/protocol.md` pairing section | still describes the old design (spec §14 item 2) | DOCUMENTED; not re-read |
| D-11 | "The QR is invalid on lock, sleep" for a LOCKED session also | `invalidate` ends both `offer` and `handshake` (VERIFIED) | VERIFIED |

## 8. Identity implementations: when macOS uses software keys

Read from `MacIdentity` (`Pairing.swift:6549` to `6751`) and `IdentityKey.swift`:

- `load()`: if the Keychain item `p256-signing-v1` exists, it is used as a **software** key
  (`SoftwareIdentityKey`), unless the enclave item `p256-secure-enclave-v1` also exists, in which case
  both are refused (`conflict`). If neither exists, the enclave item is loaded. If it is not found and
  this is not a first install, the identity is `lost`; it is never silently recreated. (VERIFIED)
- `createFirstIdentity()`, used only on first launch and after Reset Identity: if
  `SecureEnclave.isAvailable`, it creates an enclave key and, **if that fails, there is no software
  fallback** (status `unavailable`, retry later); only if the enclave is not available at all does it
  create a software key. (VERIFIED)
- Therefore the Mac uses a software key in two cases: (1) the Mac had a software identity from a build
  before hardware-backed keys, and it is never migrated; (2) the Mac has no Secure Enclave at creation.
  (VERIFIED)
- Which case applies to the owner's M4 Mac is UNKNOWN from source. The app logs
  `IDENTITY loaded protection=<value>` (`Pairing.swift:6724`); that line would settle it.
- Keychain items use `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (VERIFIED, lines 6567, 200).
  The enclave key additionally uses `.privateKeyUsage` with the same accessibility
  (`IdentityKey.swift:77`). The software key is stored as its raw representation in a generic password
  item. Whether another process of the same user could read it depends on Keychain access control
  lists that were not examined: UNKNOWN.
- Android: the identity is an AndroidKeyStore EC key, alias `bridgey.identity.p256.v1`, purposes
  SIGN and VERIFY, digest SHA-256, no StrongBox request, no user-authentication requirement
  (`IdentityKey.kt:139` to `148`). `securityLevel()` reports what the device provides
  (`IdentityKey.kt:107`). If the alias disappears while an identity existed, the key is `LOST`; a
  new key is created only by `reset()` (VERIFIED). The actual hardware level on the S23 is UNKNOWN until
  that method is read on the device.

## 9. Security findings

None of these is a break of the V1 pairing design as documented; they are the places where the code's
behaviour is weaker than a reader of the documentation might assume, or where no test protects it.

| ID | Severity | Finding | Evidence | Label |
|---|---|---|---|---|
| B-01 | Medium | **Android Forget is not durable at once.** `AndroidTrustRegistry.remove` removes the keys with `apply()`, which updates memory immediately and writes to disk asynchronously. A process kill soon after Forget could bring the pin back after a restart. The QR write path uses `commit()`, Forget does not | `DeviceCore.kt:130` to `136` (`apply()`), compare `:167` (`commit()`); `PairingCoordinator.kt:1308` to `1316` | VERIFIED (code), INFERRED (consequence; it depends on `apply()` semantics and the timing) |
| B-02 | Medium | **Mac Forget can silently not remove the pin.** `MacTrustRegistry.remove` restores the previous record when the Keychain write fails, returns nothing, and `PairingCoordinator.forget` neither checks nor reports it: it still resets device state, ends the session, and logs "revoked" | `MacTrustRegistry.swift:147` to `150`; `DeviceCore.swift:146`; `Pairing.swift:1024` to `1035` | VERIFIED (code), INFERRED (consequence: a pin remains although the user chose Forget) |
| B-03 | Low | **The phone keeps a pin when the Mac never confirms.** A pin is written before M6 and not rolled back when FINISHING fails. The result is a pin on one side only; the Mac refuses the phone until a new pairing in mode `new`. Documented as accepted in v1 (§6.4) | `PairingCoordinator.kt:4617` to `4627`, `4721` to `4727` | VERIFIED; consequence INFERRED |
| B-04 | Low | **Secrets are not wiped.** No zeroization of `ps`, derived keys or the check code in the QR files; the Mac URI string stays in published state until the phase changes | search of the QR files for wipe or zero terms returned nothing | VERIFIED (absence), INFERRED (residency) |
| B-05 | Low | **A Mac can run on a software identity key**, as in section 8. Its protection depends on the Keychain; this changes the claim "keys are hardware-backed" for that Mac | `Pairing.swift:6636` to `6643`, `6706` to `6709` | VERIFIED; which Mac is affected is UNKNOWN |
| B-06 | Low | **The always-on listener answers `qrpair.init` with a reject when no offer exists**, revealing that the app speaks QR pairing. Information only | `receiveInit` first guard returns `.close(.expiredOrUnknown)` | VERIFIED |
| B-07 | Info | **No explicit length cap on the scanned string** before `QrPairingV1.scan`. It is bounded by what a QR code can carry and by ZXing; `scan` is linear. Not a practical issue | `PairingCoordinator.kt:4479`, `QrPairingV1.kt:64` | VERIFIED (no cap), INFERRED (bounded) |
| B-08 | Info | **The Mac tick is scheduled with a wall-clock deadline** while expiry is checked with the continuous clock. A wall-clock change could delay the timer-driven UI expiry; acceptance of M1 is still checked against the continuous clock | `Pairing.swift:3039` to `3040`, `QrPairingResponder.swift:255` | VERIFIED; effect INFERRED |
| B-09 | Info | **Pins on Android are in unencrypted SharedPreferences** (app-private, `allowBackup=false`) | `PairingCoordinator.kt:586`, `AndroidManifest.xml:93` | VERIFIED |
| B-10 | Info | **The reference implementation and the vectors are not independent of the spec author.** The Python reference is separate code from the Swift and Kotlin libraries, but the same author wrote spec, reference and implementations | `qr_pairing_v1_reference.py` header | INFERRED |

Not found in the code read: a path that logs `ps`, `pid`, the URI, keys or the check code; a second
writer of QR pins besides `replacePin`; a way for a remote message to select or change the mode or
target (the mode objects are set only by local actions, `startQrPairing` and `startQrScan`).

## 10. Test vectors and tests

### 10.1 Vector file

`protocol/test-vectors/qr-pairing-v1.json` has: `description`; `inputs` (15 values: `ps`, `pid`,
`hsid`, device ids, names, both identity keys, both ephemeral private keys, both nonces, both
signatures); `expected` (35 values from the URI, `mfp`, context, key schedule, transcript hashes, the
two auth records, Done MACs, `checkCode`, `sessionKey`, `sessionId`); `invalidPoints` (8: off-curve,
`xNotReduced`, compressed, wrong prefix, short, all-zero, `xPlusP`, `yPlusP`); `reducedTwins` (2).
(VERIFIED by listing the keys.)

Both platforms load it from the repository root (`QrPairingV1Tests.swift:23`,
`QrPairingV1Test.kt:23`) and have a test named `...WholeHandshakeMatchesTheIndependentReference`.
**Whether those tests pass now is UNKNOWN: they were not run.**

### 10.2 What the vectors do not cover (VERIFIED by the key list)

- One positive handshake only, one mode, one pair of names, ASCII names, lowercase ids.
- No vector for the `repair` mode, for the `refresh` or `replace` outcomes, for non-ASCII or 64-byte
  names, for uppercase Mac ids, or for any failing message (the negative message cases are inline in
  the platform tests, not in the shared file, so they cannot show that the two platforms agree).
- No vectors for `qrpair.reject` or for the JSON line encoding of each message (the platform tests
  check a round trip; whether the Swift and Kotlin encoders emit the same bytes for every message is
  not pinned by the shared file).
- The scanner's negative corpus is duplicated in each platform's test, not shared.

### 10.3 Test coverage by area

| Area | Mac | Android | Gap |
|---|---|---|---|
| QR parse and grammar | `testOnlyTheExactGrammarIsAPairingCode`, canonical base64 | same names | no shared negative corpus; no length test |
| Handshake crypto | against the vector | against the vector | single case |
| Point validation | invalid, unreduced, twins | same | none noted |
| Strict decoding, fuzz | yes (`testRandomMutationsNeverCrash`) | yes | no cross-platform differential fuzz |
| Responder or initiator state machines | `QrPairingResponderTests` (~30 tests: replay, order, timers, forget of target, new code, identity change, caps) | `QrPairingInitiatorTest` (13 tests) | none noted at this level |
| Registry compare-and-set | via the responder with fakes | `QrPairingPhase2Test` (create, refresh, replace, spelling, failed commit) | the real Mac Keychain path is not tested; the `persist:` seam replaces it |
| Camera decoding | n/a | frame decoder tests (stride, no code, other codes) | the lifecycle of `CameraPreview` (bind, unbind) is not tested |
| Notifications and copy | yes | yes | none |
| **Coordinator wiring** (Mac `receiveQr`, `performQr`, `completeQrPairing`; Android `onQrScanned`, `runQrHandshake`, `writeQrPin`, `continueQrSession`, `completeIfConfirmed`) | **none found** | **none found** | the integration of the state machines with sessions, timers, Forget and the pin write is untested at unit level. Evidence: a search of both test trees for those function names found no match |
| Forget racing a QR pin write | the responder test covers a repair-target Forget; `IdentityTrustTests` covers a legacy reconnect race (`testAForgetRacingAPairedReconnectNeverPinsTheKeyItPresents`) | none found | no test of Forget during FINISHING or during `writeQrPin` |
| Forget durability | none | none | B-01, B-02 |
| Crash or kill during pairing | none | none | state is in memory; behaviour after restart is by construction, not tested |
| Hardware | v1 spec reports an S23 to M4 pass | | UNKNOWN from source |

## 11. Cross-platform inconsistencies found

| # | Observation | Label |
|---|---|---|
| X-1 | Line limit: 65,536 bytes on both (`Reliability.kt:11`, `Reliability.swift:4`) | VERIFIED, consistent |
| X-2 | Scan grammar: Swift `split(... omittingEmptySubsequences: false)`, Kotlin `split("&")`; same field count and order checks; same handling of a different version digit | VERIFIED by reading both; equivalent |
| X-3 | Strict JSON reader: both restrict to printable ASCII, exact keys, no escapes, integers up to 9 digits | VERIFIED by reading both (`StrictJSON` and the Kotlin counterpart, lines 473 to 502) |
| X-4 | Name sanitising: Swift uses `generalCategory` control, format, line and paragraph separator; Kotlin uses `Character.getType` for the same classes. Unicode data versions may differ between the Apple and Java runtimes | VERIFIED (code), UNKNOWN (practical differences) |
| X-5 | Timers use different clocks: Mac continuous clock, Android `elapsedRealtime`. Both count sleep (Android's documented behaviour; Mac's per man page) | VERIFIED (code), UNKNOWN (behaviour on the devices) |
| X-6 | Device id spelling: the phone sends lowercase in `ID_P`; the Mac id is whatever string the Mac carries in `ID_M` (the phone stores it exactly, `QrPairingInitiator.kt:208`); comparisons on the QR path are by UUID value, legacy reconnect by exact string | VERIFIED; whether a real Mac id string is upper or lower case is not shown by the code read |
| X-7 | The phone can no longer be a QR responder and the Mac cannot be an initiator by design; asymmetry is intended | VERIFIED |
| X-8 | Android `scan` and Swift `scan` decode canonical base64url with an exact length and re-encode check | VERIFIED by reading both |

No cross-platform inconsistency that breaks the protocol was found in the code read. Byte-for-byte
agreement of whole message lines is not pinned by the shared vectors (section 10.2).

## 12. Answers to the "not checked" items of OPEN_QUESTIONS.md section 4

| Earlier item | Answer now |
|---|---|
| The Android initiator and `PairingCoordinator.kt` end to end | The QR region, pin write, completion and Forget were read in full (sections 2 and 5). The remaining ~5,000 lines (legacy handshake, BLE, features, other session code) were not read: UNKNOWN for anything outside the QR path |
| `QrPairingWindow.swift`, `QrPairingScreen.kt`, camera code | Read: window controller and QR image rendering (Mac); camera gate, permission flow, CameraX binding and ZXing decoder (Android). Findings: permissions have rationale, denied and no-camera states; unbind on dispose; the window close equals Cancel; no `sharingType`, no screen-capture protection, as the spec says. The Mac window's view body (lines 60 to 220) was only keyword-scanned |
| Vector contents and the Python reference | Structure read (section 10.1). The reference's algorithms were not audited line by line (458 lines; only the header was read). UNKNOWN whether the file in the repository equals the reference's current output |
| Hardware behaviour | UNKNOWN. Nothing was run |
| Apple and Android TLS API behaviour | Out of scope for this V1 analysis; still UNKNOWN |
| Other uncommitted changes in the working tree | Not read; not touched |

## 13. Status of the open items in OPEN_QUESTIONS.md after this analysis

This report does not edit that file. The table gives the status each entry would have.

| Entry | New status |
|---|---|
| OQ-4 (can the Mac identity be a TLS identity) | still open; section 8 confirms the identity is a CryptoKit blob for Secure Enclave keys and raw bytes for software keys; nothing tried |
| OQ-9 (half states) | clarified: the phone keeps the pin and does not roll back (B-03); the Mac pin is written only after M6; there is no automatic cleanup. The decision is still the owner's |
| OQ-12 (line limit) | clarified: both platforms use 65,536 in V1 |
| OQ-15 (Android Forget durability) | **confirmed as a real code difference** (B-01); consequence INFERRED; still needs the owner's decision |
| OQ-17 (hardware: lock notification, sleep clock) | unchanged: observers exist, behaviour UNKNOWN |
| OQ-22 (`docs/protocol.md` outdated) | unchanged, not re-read |
| C-6 (RFC citations) | unchanged: not checked |
| C-7 (Secure Enclave "implemented for new identities") | refined in section 8 (when the Mac uses software keys) |
| C-8 (Android trust store not encrypted) | confirmed (B-09) |
| C-9 (`ps` in `Phase.showing`) | confirmed (B-04); the phone side also retains `ps` in the initiator until collection |
| New | B-02: Mac Forget ignores a Keychain write failure |
| New | no coordinator-level tests for the QR flow on either platform (section 10.3) |
| New | the vector set has one positive case and no shared negative message vectors (section 10.2) |

## 14. What remains UNKNOWN

- Whether any test currently passes (nothing was run), and whether the vector JSON equals the reference output.
- Hardware behaviour: sleep and lock invalidation, Keystore security level on the S23, whether the
  owner's M4 uses a Secure Enclave or a software identity.
- The unread parts of `PairingCoordinator.kt` and the Mac coordinator, including the completion path
  that sends the first `features.update`, and the diagnostics layer's treatment of peer ids.
- Whether copies of the QR URI or secrets remain in UI render buffers or the heap after the offer ends.
- Keychain access-control behaviour for the software identity key.
- Whether the Android Keystore key on the S23 is hardware-backed (`securityLevel()` not read on a device).
- Real-world effect of B-01 (timing of `apply()`) and B-02 (how often a Keychain write fails).

## 15. Decisions that genuinely need the owner

This analysis makes no design decisions. The facts above raise these questions for the owner, none of
which this report answers:

1. Whether Android Forget should be made synchronous and checked (B-01), and whether Mac Forget should
   report and handle a failed Keychain write (B-02). These are fixes to V1 behaviour, separate from V2.
2. Whether a phone should roll back a pin it created when the first confirmed connection fails (B-03).
3. Whether to find out, on the owner's M4 and S23, which identity protection level is in use (section 8),
   before any V2 decision that depends on hardware-backed keys.
4. Whether to add the missing tests (section 10.3) before V2 work, and whether the shared vectors should
   gain negative message cases and a second mode.
5. When and who performs the human cryptographic review of V1, which the V1 specification already
   requires before any use beyond the developer.
