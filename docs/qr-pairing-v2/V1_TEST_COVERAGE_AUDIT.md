# QR Pairing v1: test coverage audit

Date: 2026-12-05. Read-only. **No code, test, existing document, planning file or git state was changed;
nothing was built or run; the Python reference was not executed.** This file is the only new artefact.

Starting state: B-01 (Android) and B-02 (macOS) Forget fixes implemented and focused-tested earlier
(6/6 and 11/11 passing, recorded in the previous steps, not re-run here); 41 changed or untracked
entries in the working tree before this audit.

## Labels

| Label | Meaning |
|---|---|
| VERIFIED | confirmed by reading the named source or the named test's assertions |
| INFERRED | a conclusion drawn from verified code; the reasoning is given |
| UNKNOWN | cannot be established from the sources read; what would settle it is given |

Test names alone were never taken as coverage; the assertions were read. **"Covered" below describes
what a test asserts if it runs. Whether any test currently passes is UNKNOWN for the QR suites (not run in
this audit).**

Levels: **U** unit (pure state machine or function, fakes), **R** registry or storage level, **I**
integration (real coordinator, sessions, timers), **H** hardware or manual.

## 1. Executive summary

- The **protocol core is thoroughly tested** on both platforms: payload grammar, key schedule and every
  intermediate value against one shared vector, point validation with unreduced coordinates,
  strict message decoding, a one-shot sealer, fuzzing for crashes, and both state machines (Mac
  responder: 26 tests; Android initiator: 13) driven by a peer built only from the phase-1 core.
- **The coordinators are not tested at all** (VERIFIED by search): no test on either platform references
  `onQrScanned`, `startQrScan`, `runQrHandshake`, `writeQrPin`, `continueQrSession`, `completeIfConfirmed`
  (Android), nor `receiveQr`, `performQr`, `completeQrPairing`, `startQrPairing`, `showQrPairingWindow` (Mac).
  Everything between the state machine and the Trust Registry, the sessions and the timers (hand-over,
  Finishing, Forget races, sleep and lock observers, cancellation, duplicate frames) is exercised only by
  the hardware test that the v1 specification reports.
- The **shared vectors cover one positive handshake** and the invalid-point cases. Every other negative
  case lives in platform tests that duplicate each other by hand, so agreement between platforms on those
  cases is by convention, not by shared data.
- **Several security checks have a production implementation but no test that exercises their failure
  branch**: on the phone, wrong `FIN_M`, wrong `ID_M` versus `mid`, a tampered or duplicated M3; on the Mac,
  a valid-AEAD M4 whose `SIG_P`, `FIN_P`, key, id or platform is wrong; and on Android an invalid identity
  key inside the auth payload (the macOS suite has that test, the Android suite does not).
- **Diagnostics and sensitive-data exposure are tested only for notification text.** No test checks logs,
  diagnostics events, state objects or memory.
- Persistence failure and rollback are covered at **registry level** on both platforms (and now for Forget),
  not at the level where a failure ends a pairing session.

## 2. Files inspected

Tests (assertions read unless noted):
`macos/Tests/BridgeyMacTests/QrPairingResponderTests.swift` (full, 441 lines),
`QrPairingV1Tests.swift` (lines 20 to 72 and 160 to 370; **the handshake-against-reference test, lines 72 to 160, was not read**),
`QrPairingCopyTests.swift` (test names only), `MacTrustRegistryTests.swift` (full),
`IdentityTrustTests.swift` (QR-related parts);
`android/app/src/test/java/dev/bridgey/android/QrPairingInitiatorTest.kt` (full, 284 lines),
`QrPairingPhase2Test.kt` (lines 1 to 110 earlier, 110 to 228 now),
`QrPairingV1Test.kt` (lines 20 to 60 and 158 to 214; the remaining lines by name),
`ForgetReliabilityTest.kt` (written in this work stream), `ManifestPermissionsTest.kt` (permission list),
`IdentityTrustTest.kt` and `BleControlPlaneTest.kt` (QR mentions only).

Production code: `QrPairingResponder.swift`, `QrPairingV1.swift` (earlier full reads), `Pairing.swift`
(QR coordinator region 2815 to 3095, Forget 1024 to 1050), `PairingCoordinator.kt` (QR region 4433 to 4732,
`completeIfConfirmed` 4360 to 4431, Forget 1308 to 1340), `QrPairingInitiator.kt` (full),
`QrPairingPhone.kt` (full), `QrPairingV1.kt` (`parseAuthentication`, scan), `DeviceCore.kt` (registry),
`QrPairingScreen.kt` (camera), `MacTrustRegistry.swift`.

Vectors: `protocol/test-vectors/qr-pairing-v1.json` (key structure only), `protocol/tools/qr_pairing_v1_reference.py`
(header only).

## 3. Test inventory

| File | Tests | Level | Scope |
|---|---|---|---|
| `QrPairingV1Tests.swift` (Mac) | 16 | U | payload, grammar, whole handshake vs the reference, point validation, auth-payload parser, strict messages, sealer, `pid` compare, fuzz |
| `QrPairingV1Test.kt` (Android) | 14 | U | the same minus: invalid identity key in the auth payload, `pid` compare |
| `QrPairingResponderTests.swift` | 26 | U | Mac state machine, modes, replay and order, timers, invalidation, forget of target, caps rules |
| `QrPairingInitiatorTest.kt` | 13 | U | phone state machine, modes, rejects, fingerprint and signature checks |
| `QrPairingPhase2Test.kt` | 18 | R and U | `replacePin`, QR frame decoding, line-reader deadlines, admission caps, copy |
| `QrPairingCopyTests.swift` | 9 | U | copy and banners, code display |
| `MacTrustRegistryTests.swift` | 11 | R | `replacePin`, rollback, Forget (new) |
| `ForgetReliabilityTest.kt` | 6 | R | Forget outcome and rollback (new) |
| Other | | | `IdentityTrustTests.swift` (legacy confirm gate, Forget racing a reconnect at gate level), `IdentityTrustTest.kt` (same on Android, CompletionGate), `ManifestPermissionsTest.kt` (permission set includes CAMERA with a QR comment) |

## 4. Coverage matrix

Columns: what the tests assert; level; Android versus macOS; remaining gaps.

### 4.1 Areas 1 to 8: payload, crypto, messages, state machines

| # | Area | What is asserted | Level | Android vs Mac | Gaps |
|---|---|---|---|---|---|
| 1 | Payload parsing and validation | Exact grammar: wrong prefix, key order, case, percent-encoding, wrong base64 alphabet, short and long fields, trailing text; non-canonical last character; newer version (`v=2`, `v=12`) (Swift `testOnlyTheExactGrammar…`, Kotlin equivalent); payload round trip and at most 200 bytes | U | equivalent; each has its own corpus | duplicate keys and `&&`/empty fields are only covered through the fixed field count; no shared corpus; version-digit edge cases (`v=0`, `v=1x`) not asserted |
| 2 | Malformed and oversized QR input | Fuzz of mutated URIs (Swift `testRandomMutationsNeverCrash`, 2,000 per seed, mutations up to a few characters, seed length about 200 characters); Android the same by name | U | Mac verified by assertions; Android by name and a partial read | **no test with an oversized or pathological input** (kilobytes of text, huge digit runs, very long `v=`); the camera path limits input only by what a QR code can carry (INFERRED, `PairingCoordinator.kt:4479`) |
| 3 | Primitives and key derivation | Every intermediate value of one handshake equals the independent reference (35 expected values); wrong secret gives another binder | U | both load the same vector | one positive case only; no vectors for a second `ps`, for `repair`, for `0` leading-zero check code, or for a 64-byte name |
| 4 | Messages M1 to M6 | Round trip of every kind; a real phone built from the core drives the responder through M1 to M6 and the write (`testANewPhonePairsEndToEnd`, line 127); a real Mac from the core drives the initiator (`runToWrite`) | U | Mac side tested through 26 cases, phone side 13 | see rows 5 and 6 |
| 5 | Transcript and signatures | Phone verifies M3 only when the signature, fingerprint pass (`aMacThatCannotSignForTheScannedKeyIsRejected`, `aMacWhoseKeyIsNotTheScannedFingerprintIsRejected`); Mac: a tampered M4 record fails decryption (`testATamperedPhoneAuthOrWrongDoneFails`, line 289); a wrong DONE fails | U | **gaps on both**: phone: wrong `FIN_M`, `ID_M` deviceId that differs from `mid`, a tampered or reflected M3 record are not asserted; Mac: an M4 whose AEAD is valid but `SIG_P`, `FIN_P`, key, deviceId equal to the Mac's own id, or `platform` is wrong is not asserted (the helper `Phone` only builds valid M4 records) |
| 6 | Replay protection | Mac: M1 replayed on the locked session fails (line 280); a second phone with the same QR gets `busy`; an unknown `pid` while locked never learns of the lock (line 257); an old code after "New Code" gets `expired_or_unknown` (line 388); five bad binders end the offer (line 245) | U | Mac only; phone-side replay of M2/M3 (duplicate or out-of-order) tested only for a Done before M2 and for another handshake id | replay of M3 and M5 on the phone; replay across offers on the Mac beyond the "new code" case |
| 7 | Strict decoding | One flat object, exact keys, no duplicates, no escapes, no nesting, canonical base64 with exact sizes, lowercase ids, version number forms (`true`, `"1"`, `2`, `1.0`, `01`, `-1`, `1e0`), printable ASCII only on raw bytes (Kelvin sign, Cyrillic letter, NBSP, BOM, controls), unknown reject reasons, a non-qrpair kind | U | Mac asserted line by line; Android by name and the Kotlin reader read partly | lines longer than 65,536 bytes: the limit is enforced in `readQrLine` (tested by `endOfStreamBefore…`, `aDripFeeding…` for deadlines) but not tested for the size cap itself |
| 8 | State machine transitions | Mac: every phase and outcome (`showing`, `connecting`, `confirm`, `finishing`, `paired`, `ended(...)`) is reached by at least one test; `accept` and `decline` only in the right phase; another session cannot drive the locked handshake. Android: new, refresh, repair same key, repair other key, wrong Mac, rejects, out-of-order | U | asymmetric by design; Android has no `ConfirmReplace` waiting logic test because that logic is in the coordinator | `pinWritten(.refreshed)` and `.replaced` results on the Mac are never fed to the responder (only `.created` and `.failed`); `invalidate(.identityChanged)`, `invalidate(.targetForgotten)` and `sessionEnded` while locked are not asserted |

### 4.2 Areas 9 to 16: timers, user, trust, persistence, Forget, hand-over

| # | Area | What is asserted | Level | Android vs Mac | Gaps |
|---|---|---|---|---|---|
| 9 | Timeouts and offer expiry | Mac: offer expires on the injected clock at 121 s; `tick()` ends the offer at 120 s, M4 at 15 s, the user at 120 s, M6 at 130 s with a 125 s no-op (line 343); "sleep-aware" is tested only as a clock being injected | U | Android: `readQrLine` deadlines (a line within the deadline, drip-feeding cannot stretch a step, end of stream) | boundary at exactly 120.0 s; Android timeouts `QR_AWAIT_DONE_MILLIS` 130 s, `QR_CONFIRM_MILLIS` 120 s, `QR_FINISHING_MILLIS` 15 s and the 15 s resolve are in `PairingCoordinator` and untested; the real sleep behaviour of the clock is UNKNOWN (hardware) |
| 10 | Accept and decline | Mac: accept sends M5 and enters `finishing`; decline rejects `declined` and writes nothing (line 327); nothing to accept after a failure (line 309) | U | Mac only; the phone has no accept step | the Mac window buttons and the activation of the window on `confirm` are untested |
| 11 | New versus repair | Mac: mode `new` with a pinned device and another key fails closed; the same key is a refresh under the stored name; another spelling of the same UUID fails; repair with another key is a replacement of exactly the target; repair with the same key is a refresh; repair offer scanned by another phone writes nothing. Android: precheck `AlreadyPaired`, `OtherMac`; repair replacement asks confirmation; refresh does not | U | equivalent | repair mode never exercised end to end at coordinator level; the repairable-phone rule (`isRepairablePhone`) is tested only through `MacTrustRegistryTests` |
| 12 | Trust Registry create, refresh, replace | Mac `replacePin`: all four results, compare-and-set mismatch, UUID spelling, rollback on failed write, verified platform rules. Android `replacePin`: create, refresh, replace drops metadata, spelling, failed `commit()` | R | equivalent | the real Mac Keychain path (the `persist:` seam replaces it); the coordinator's use of the result (ending other sessions, reset on replacement) |
| 13 | Persistence failures and rollback | Mac `testAFailedPinWriteRollsBack`, Android `aFailedCommitIsAFailedWrite`; Forget failures (new `MacTrustRegistryTests`, `ForgetReliabilityTest`); responder `testASaveFailureEndsWithoutPairing` | R and U | equivalent at registry level | **no test shows that a failed write on the phone prevents M6**, or that a failed Mac write leaves the phone's pin (B-03 behaviour) and what the user sees |
| 14 | Forget during pairing | Mac: Forget of the repair target ends the offer (line 234, responder level). Android: nothing for QR | U | Mac only | Forget while LOCKED, in `confirm`, in `finishing`; Android: Forget during `Finishing` (the guard in `completeIfConfirmed`, `PairingCoordinator.kt:4389` to `4398`) and Forget of a repair target during a scan (`PairingCoordinator.kt:1308`) are untested |
| 15 | Forget during an active session | Forget removal result and rollback only at registry level (new tests); `IdentityTrustTests.testAForgetRacingAPairedReconnectNeverPinsTheKeyItPresents` tests the confirm gate | R | | the coordinator `forget` itself (failure branch: no reset, session ended, message) has no test; this is the code added in B-01 and B-02 |
| 16 | Session hand-over after pairing | The derived `session_id` and `session_key` equal the phone's and the Mac's values (`runToWrite`, `testANewPhone…`); `CompletionGate` logic (`IdentityTrustTests`, `IdentityTrustTest`) | U | | the use of those values by the coordinators (`continueQrSession`, `completeQrPairing`), the Mac's first `features.update`, the 15 s Finishing watchdog, ending older sessions of the same device: untested |

### 4.3 Areas 17 to 22: interruption, lifecycle, cross-platform, diagnostics

| # | Area | What is asserted | Level | Android vs Mac | Gaps |
|---|---|---|---|---|---|
| 17 | Interruption and reconnect | none at coordinator level; responder: a failed or unexpected message ends the locked session | U | | connection dropped at each step, phone Wi-Fi loss, Mac restart, reconnect after a failed pairing (the half-state of B-03) |
| 18 | Cancellation and lifecycle cleanup | Mac: `invalidate(.cancelled)` rejects `declined`; new code replaces the old; `reset` is used by `closeQrPairing` (untested). Android: `cancelQr` generation logic untested | U | | window close, app quit, Cancel during each phase, secrets erased (not asserted anywhere) |
| 19 | Sleep and screen lock | Mac: `invalidate(.sleep)` and `.screenLocked` at responder level (line 375) | U | Mac only | the observers (`Pairing.swift:3062` to `3073`) and delivery of `com.apple.screenIsLocked`: hardware, UNKNOWN |
| 20 | Cross-platform compatibility | the shared vector run by each platform; each state machine against a peer built from its own platform's core | U | | the Mac-generated QR image (`CIQRCodeGenerator`) is never decoded by the Android scanner in a test (Android tests decode a ZXing-rendered image); the real Mac responder is never driven by the real Android initiator in a test |
| 21 | Shared vectors and negative cases | see section 6 | U | | see section 6 |
| 22 | Diagnostics and sensitive data | notifications never carry the code (Android `notificationsNeverCarryTheCode`, Mac `testBannersNeverCarryTheCode`); copy tests | U | equivalent | **no test of diagnostics events, logs, state objects or retained secrets**; the `Phase.showing(uri:)` holding `ps`, retention after expiry and the absence of wiping are not asserted |

## 5. Coordinator-level analysis

### 5.1 What exists
- Both coordinators' QR code is real production code reading and mutating real sessions, a real
  registry, timers and sockets. VERIFIED by reading it.
- **No test reaches it.** A search of `android/app/src/test` and `macos/Tests` for the QR
  coordinator entry points returned no match (VERIFIED earlier and re-confirmed for this audit:
  `runQrHandshake`, `continueQrSession`, `writeQrPin`, `onQrScanned`, `startQrScan`, `completeQrPairing`,
  `receiveQr`, `startQrPairing`, `showQrPairingWindow`).
- The responder test passes `now:` and `random:` and takes pin lookups as closures, so the state machine is
  deterministic. The coordinator has no equivalent seam: it owns `Session`, `NWListener`/`ServerSocket`,
  `DispatchQueue.main`, `SystemClock` and Keychain/SharedPreferences directly. INFERRED: an integration
  test would need a small test seam or a fake transport; nothing of that kind exists in the repository.

### 5.2 What the missing coordination hides (each is VERIFIED code with no asserting test)

| Path | Production code | Why it matters |
|---|---|---|
| Phone: pin written before M6; failure aborts without M6 | `PairingCoordinator.kt:4617` to `4618` | an ordering bug would let M6 go out without a pin or the reverse |
| Phone: older sessions of the same Mac ended in the same step as the pin | `4689` to `4693`, `4703` to `4705` | otherwise an old session continues against a new pin |
| Phone: Finishing, 15 s watchdog, pin not rolled back | `4721` to `4727`, `3042` | B-03 behaviour |
| Phone: Forget during Finishing wins | `4389` to `4398` | revocation vs completion race |
| Phone: `onQrScanned` called per frame, claimed once, rescan delay | `4479` to `4538` | duplicate submissions |
| Phone: ConfirmReplace watcher ends on Mac data or close | `4592` to `4615` | replace confirmation cannot outlive a dead Mac |
| Mac: sleep, screen sleep, lock invalidation | `Pairing.swift:3062` to `3073` | offer must die |
| Mac: `completeQrPairing` writes, ends others, resets on replacement, installs the session key | `2972` to `3014` | the whole trust write and hand-over |
| Mac: window close equals Cancel | `QrPairingWindow.swift:34` | lifecycle cleanup |
| Both: admission caps use the pure rule functions, which are tested; their call sites are not | `admitIncoming` | DoS limits |

### 5.3 Conclusion
The pure rules and the state machines are well tested; **the glue that applies them is not**.
For the trust-critical paths (pin write, ending sessions, Forget, hand-over) the only evidence is the
hardware test reported in the v1 specification (DOCUMENTED, not reproducible from the repository).

## 6. Shared test vector analysis

### 6.1 What is shared
`protocol/test-vectors/qr-pairing-v1.json` holds `inputs` (15), `expected` (35), `invalidPoints` (8),
`reducedTwins` (2) (VERIFIED, key listing). Both `QrPairingV1Tests.swift` (line 23) and
`QrPairingV1Test.kt` (line 23) load it from the repository and both have a whole-handshake test against
it. The values asserted from it in the parts read: URI round trip; `mfp` equals SHA-256 of the identity
key; invalid and unreduced points rejected, reduced twins accepted; `macAuthRecord` opens only with the
right key, AAD, pid and direction; the sealer reproduces the vector's record; `t3`, `t4` parse and the
parser rejects variants.

### 6.2 Cases that exist only in platform tests
- The scan negative corpus (each platform writes its own list).
- The whole strict-message corpus: unknown keys, duplicates, upper-case ids, wrong sizes, missing padding,
  nested values, escapes, `v` forms, printable-ASCII attacks. The Mac test is visible line by line; the
  Kotlin one was read by name.
- The `QrPairingNames` sanitising cases and the copy.
- Fuzz.

### 6.3 What the vector does not contain (VERIFIED by the key list)
One positive case; mode-independent; no JSON line encodings of messages; no negative message vectors;
no `repair`, `refresh`, `replace` data; no long or non-ASCII names; no upper-case Mac id; no vector
for the check-code leading-zero formatting; no `reject`; no size-limit cases.

### 6.4 Can the reference and vectors be verified independently?
- The reference is stdlib-only Python that implements P-256, ECDSA (fixed nonce), AES-GCM, HKDF and
  the TLV itself (header, VERIFIED). So its values are computed without CryptoKit or JCA.
  If both platform suites pass against it, that is real cross-evidence for the primitives and the
  transcript. **Whether they pass is UNKNOWN (not run).**
- It is not independent of the specification's author (INFERRED: the same document defines the spec, the
  reference and the implementations), and no third-party test vectors (Wycheproof, RFC 5869, NIST) are
  referenced for HKDF, ECDSA or AES-GCM in these files (UNKNOWN beyond the parts read).
- Reproducibility: the header gives the regeneration command. Whether the committed JSON equals the
  current output of the script cannot be established without running it: UNKNOWN.
- The reference's 458 lines were not audited line by line.

## 7. Cross-platform test differences

| Topic | macOS | Android | Note |
|---|---|---|---|
| Invalid identity key inside the auth payload | `testAnInvalidIdentityKeyInTheAuthPayloadIsRejected` (assertion over every invalid point) | **no test**; the production check exists (`validatedPoint(key)` in `parseAuthentication`, VERIFIED) | parity gap, cheap to close |
| `pid` constant-time compare | `testPidComparison` | no test; `pidEquals` is a Mac responder function | by design asymmetry |
| State machine tests | 26, responder | 13, initiator | different protocols' sides |
| Counter-party | a phone built from the Swift core | a Mac built from the Kotlin core | neither runs against the other platform's real implementation |
| Frame decoding | none | `QrFrameDecoder` (stride, no code, other codes, rendered ZXing code) | Mac's `CIQRCodeGenerator` output is not decoded in any test |
| Line reader deadlines | in `QrPairingResponderTests` the caller supplies the clock | `readQrLine` deadline tests | different mechanisms |
| Name sanitising | `testDisplayNamesAreSanitized` | `displayNamesAreSanitized` | same inputs; whether the Apple and Java Unicode tables differ for other characters is UNKNOWN |
| Admission caps | `testIncomingCapsEvictTheOldestOfTheBusiestAddress` | `incomingAdmissionEvictsTheOldestOfTheBusiestAddress` | same cases |
| Replace confirmation wording | `QrPairingCopyTests` | `onlyTheReplaceConfirmationSaysSettingsStartFresh` | equivalent |

## 8. Prioritized missing-test proposal

None of these exists today (checked against the inventory). Each says whether it is a unit test (U), needs
a small test seam in production code (S, an owner decision), or needs hardware (H).

### P0: security-critical

| ID | Scenario | Platform | Expected | Production code | Why | Type |
|---|---|---|---|---|---|---|
| P0-1 | Valid-AEAD M4 with a wrong signature: `SIG_P` over another transcript; or `FIN_P` wrong; or `IK_P` equals the Mac's key; or deviceId equals the Mac's own; or `platform` not `android` | macOS | `.close(.failed)`, phase `ended(.failed)`, no `.write` | `QrPairingResponder.receive` `.awaitPhoneAuth` (lines 316 to 329) | only tampered ciphertext is tested today, so the signature and Finished checks have no failing-branch test | U (extend the test helper `Phone` with a forge flag) |
| P0-2 | M3 with a wrong `FIN_M`; M3 whose `ID_M` deviceId differs from `mid`; M3 record tampered; M3 before M2; M2 delivered twice; M3 delivered twice | Android | `Step.Fail(WRONG_MAC or PROTOCOL)`; no M4; no write | `QrPairingInitiator.receive`, `macAuth` (lines 122 to 197) | the three checks `idOk`, `finOk` and AEAD open have no test of their own, only `keyOk` and the signature do | U (extend `TestMac` with flags) |
| P0-3 | Invalid points as `IK_M` and `IK_P` inside otherwise valid auth payloads | Android | `parseAuthentication` returns null | `QrPairingV1.parseAuthentication` | macOS has it, Android does not; the production check is present | U, trivial |
| P0-4 | Forget (success) during Finishing and during `ConfirmReplace` | Android, macOS | the session does not become connected; no pin written; or the pin removed; user sees a stopped pairing | `PairingCoordinator.kt:4389` to `4398`, `Pairing.swift` forget and `completeQrPairing` | trust-critical race, only hardware today | I, needs S |
| P0-5 | Forget failure branch of the coordinator (the code added for B-01 and B-02): pin remains, no reset, session ended, failure message, no `revoked` log | Android, macOS | as written in the Forget docs | `PairingCoordinator.forget`, `PairingCoordinator.forget(deviceID:)` | the newest trust-related code has only registry-level tests | I, needs S |

### P1: reliability and lifecycle

| ID | Scenario | Platform | Expected | Code | Why | Type |
|---|---|---|---|---|---|---|
| P1-1 | `pinWritten(.refreshed)` and `.replaced` | macOS | phase `paired`, returns true | `QrPairingResponder.pinWritten` | only `.created` and `.failed` are fed | U |
| P1-2 | `invalidate(.identityChanged)` and `.targetForgotten` while LOCKED; `sessionEnded` in each phase; `accept()` in the wrong phase | macOS | right outcomes; `reject` before close | `invalidate`, `sessionEnded`, `accept` | lifecycle edges of the state machine | U |
| P1-3 | Exact expiry boundary (120.0 s versus 120.001 s) and tick at the exact step deadline | macOS | consistent between `receiveInit` and `tick` | `QrPairingResponder.swift:255`, `421` | off-by-one between the two clocks checks | U |
| P1-4 | Phone pin-write failure prevents M6 | Android | `SAVE_FAILED`, no M6 sent | `PairingCoordinator.kt:4617` to `4618` | ordering of pin and M6 | I, needs S |
| P1-5 | First post-pairing message: Mac sends `features.update` first; any other message in Finishing ends the session; 15 s watchdog; the pin remains (B-03 documented) | Android, macOS | as the spec says | `continueQrSession`, `completeQrPairing`, `completeIfConfirmed` | hand-over contract | I, needs S |
| P1-6 | Duplicate camera frames and a rescan delay: one claim per scan | Android | exactly one handshake | `PairingCoordinator.kt:4479` to `4538` | duplicate submissions | I, needs S |
| P1-7 | Cancellation at every phase leaves no running job, socket or state; `cancelQr` generation guards stale callbacks | Android | idle, socket closed | `cancelQr`, `qrSetState` | stale callback race | I, needs S |
| P1-8 | Window close equals Cancel and ends a LOCKED session with a reject | macOS | phase idle, session closed | `QrPairingWindow.swift:34`, `closeQrPairing` | lifecycle cleanup | I, needs S |
| P1-9 | Diagnostics and logs never contain `ps`, `pid`, the URI, keys, MACs, the check code | both | grep of recorded events and log output | diagnostics `qr` category, `NSLog`, `Log.*` | rule N10 has no automated check | U or I, depends on whether diagnostics are injectable (UNKNOWN) |
| P1-10 | Sleep, screen sleep and screen lock call `qrInvalidate` | macOS | offer invalid | `Pairing.swift:3062` to `3073` | observer wiring | I with a notification post, plus H for real delivery |

### P2: interoperability and edge cases

| ID | Scenario | Platform | Expected | Why | Type |
|---|---|---|---|---|---|
| P2-1 | Shared negative message corpus: encoded lines for each kind plus mutated variants and the expected accept or reject, in one JSON file read by both | both | identical decisions | today the corpus is duplicated by hand | U, needs the vector file extended (a separate task; regenerating needs the reference script) |
| P2-2 | A second positive vector with `repair`, a 64-byte non-ASCII name, an upper-case Mac id and a check code with a leading zero | both | all values equal the reference | one case today | U |
| P2-3 | A Mac-rendered QR image decoded by the Android decoder | both | same payload | the two renderers and the decoder are never connected | U with a fixture PNG, or H |
| P2-4 | Real Swift responder against the real Kotlin initiator, replayed from recorded lines | both | full pairing | cross-implementation evidence in CI | U with a recorded transcript (the shared vector already is one) or I |
| P2-5 | Replay of M3 and M5 against the initiator; reflection of Mac records | Android | fail | mirrors the Mac replay tests | U |
| P2-6 | Android `QrPairingNames` and Swift display names on a broader Unicode corpus | both | same result | Unicode table differences | U |
| P2-7 | Version-digit forms in the scanner: `v=0`, `v=1x`, `v=` | both | `notBridgey` or `newerVersion` as specified | parser edge | U |

### P3: additional hardening

| ID | Scenario | Platform | Expected | Why | Type |
|---|---|---|---|---|---|
| P3-1 | Oversized scan input (kilobytes to megabytes) and a one-megabyte line to `readQrLine` | both | fast rejection, no allocation spike | B-07, DoS | U |
| P3-2 | Zeroization hooks: nothing asserts it today; a test would only be meaningful after an owner decision to add wiping | both | n/a | B-04 | decision first |
| P3-3 | Differential fuzz of scan and decode between platforms | both | same classification | catches drift | U with shared seeds |
| P3-4 | 50 pairings and Forgets in a row | both | no leak, no stuck listener | endurance | H |
| P3-5 | Concurrent M1 from two sessions under the real queue discipline (stress) | macOS | one lock | the responder is not thread-safe by itself (INFERRED: caller serialization) | I, needs S |

## 9. Recommended implementation order

1. **Cheap parity and negative unit tests** (P0-1, P0-2, P0-3, P1-1, P1-2, P1-3, P2-5, P2-7): no
   production change, same helpers, high security value. Decision needed: none beyond approval.
2. **Run and record the existing QR suites** once, to turn "UNKNOWN whether they pass" into a baseline.
3. **Shared vectors** (P2-1, P2-2, P2-4): needs the reference script to be run and the JSON regenerated, a
   separate approved task.
4. **Decide the coordinator test seam** (S): the integration tests (P0-4, P0-5, P1-4 to P1-8, P1-10) need a
   way to drive `PairingCoordinator` without real sockets and timers. That is a design choice for the
   owner (a fake transport and an injectable clock, or extracting the glue into testable functions). This
   audit does not choose it.
5. **Diagnostics hygiene** (P1-9) after step 4 or earlier if the diagnostics recorder is already
   injectable (UNKNOWN).
6. **Hardware checklist** (sleep, lock, endurance, real Mac to real Android) as the existing v1 plan
   describes, plus the new Forget cases.

## 10. Remaining unknowns

- Whether any QR test passes today. Nothing was run in this audit; the only recorded runs are the
  Forget-focused ones.
- The assertions of `QrPairingV1Tests.swift` lines 72 to 160 (whole handshake), most of
  `QrPairingV1Test.kt`, and `QrPairingCopyTests.swift` beyond names. Their coverage is therefore
  reported by name for those parts.
- The contents of the vector JSON values and the reference's algorithms (structure and header only).
- Whether diagnostics are injectable for a log-hygiene test; whether the CI runs both suites.
- Whether other test files in the repository exercise a coordinator QR path indirectly (a search for
  the QR entry points found none; coverage through general session tests was not searched exhaustively).
- All hardware behaviour: sleep clock, lock notification, camera lifecycle, real scan of a Mac-rendered
  code, Keychain failures, Keystore behaviour.
- Which proposed integration tests are feasible without changing production code. That depends on the
  seam decision in section 9, step 4.
