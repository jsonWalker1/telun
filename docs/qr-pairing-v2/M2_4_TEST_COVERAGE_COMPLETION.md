# M2.4 — QR Pairing V1 test coverage completion: audit and plan

> **Update 2026-12-08.** The counts and the Forget tests in this document describe the tree **before** the integration with Durable Forget. In the integrated tree the suites have Android 1098 and macOS 1152 tests, 0 failures, and several Forget rollback tests were removed as superseded (list in `DURABLE_FORGET_INTEGRATION.md` section 5).

Date: 2026-12-06. **Status: the approved steps are done (T0, T1, U1 completed on both platforms, T3, T4, T7 prepared but not executed, T8);
results are in sections 11–15; later U1 results are in `M2_4_U1_FULL_HANDSHAKE_REPLAY.md`. Sections 1–9 are the plan as it was approved, kept for the record.** Not done by decision: T5, T6, further
coordinator seams. HEAD `74550de`, branch `feature/multi-mac-attention`, no commit; production code unchanged by this
task (the only production-side files in the working tree are the earlier M2.x ones). TLS and new transports are out of
scope. (Not to be confused with `M2_4_QR_V1_CLOSURE_AND_TLS_TRANSITION.md`.)

> **Documentation update, 2026-12-06 (M2.4 documentation closure).** This report was written before the U1 production
> change and its review. It now records U1 as completed on both platforms and the final counts after U1. All test
> numbers in this report are **historical results taken from the reports**; no test or build was run during the
> documentation task. Software tests (run) and hardware tests (**none run**) are kept strictly apart.
Labels: VERIFIED (read or searched this session), INFERRED, UNKNOWN. Test names are never taken as coverage on their
own; where I rely on a name only, it is said.

## 1. Does the old audit still match the code?

`V1_TEST_COVERAGE_AUDIT.md` (2026-12-05) is **partly stale**; the central conclusion still holds.

| Claim of the old audit | Now |
|---|---|
| Coordinators are not tested at all | **Still true for the glue**: a search of `android/app/src/test` and `macos/Tests` for `onQrScanned, startQrScan, runQrHandshake, writeQrPin, continueQrSession, completeIfConfirmed, receiveQr, performQr, completeQrPairing, startQrPairing, showQrPairingWindow, PairingCoordinator(` returns nothing (VERIFIED). Since M2.3c the trust transactions inside them are tested through `TrustTransactions`, `QrCompletion`, `QrRevocation`, `QrSessionRules` |
| Phone side: wrong `FIN_M`, wrong `ID_M`, tampered or duplicate M3 untested | **Covered since M2.2** (initiator tests: wrong finished, other device id than `mid`, tampered record, wrong direction key, invalid ephemeral key, M3 before M2, duplicate M2/M3) |
| Mac side: valid-AEAD M4 with wrong signature/finished/key/id/platform untested | **Mostly covered since M2.2** (`M4Fault`: signature by another key, over another transcript, wrong finished, uppercase id, wrong platform; Mac's own device id) |
| Android invalid identity key in the auth payload untested (parity gap) | **Covered** (`anInvalidIdentityKeyInTheAuthPayloadIsRejected`) |
| `pinWritten` only fed `.created`/`.failed`; invalidation and phase edges, exact 120 s boundary | **Covered** (refresh/replace end `paired`, every invalidation outcome, `sessionEnded`, accept/decline outside their phase, 120 s inclusive, each step timer exactly at its deadline) |
| Forget: failure branch and rollback only at registry level | Registry level now both platforms for Forget (B-01/B-02), `replacePin` rollback (O-1), plus Mac `QrRevocation` and Android `TrustTransactions.forget` |
| Android: nothing for Forget during a QR scan | Trust level covered (Forget then guard refuses; Forget before a refresh commit fails); coordinator level not |
| Whether the suites pass: UNKNOWN | Focused sets run in M2.3c/M2.3f: Android 98/98, macOS 121/121 (not the full suites) |

Inventory now (counts of `@Test` / `func test`, VERIFIED): Android `QrPairingV1Test` 15, `QrPairingInitiatorTest` 21,
`QrPairingPhase2Test` 18, `TrustTransactionsTest` 14, `ReplacePinRollbackTest` 12, `ForgetReliabilityTest` 6,
`IdentityTrustTest` 12; macOS `QrPairingV1Tests` 16, `QrPairingResponderTests` 35, `QrPairingCopyTests` 9,
`QrPairingCompletionTests` 11, `MacTrustRegistryTests` 11, `IdentityTrustTests` 14, `MacIdentityTests` 25.
CI (`.github/workflows/ci.yml`) runs `:app:testDebugUnitTest :core:discovery:testDebugUnitTest` and
`swift test -Xswiftc -warnings-as-errors` (VERIFIED); my new tests have not been built with that flag (risk for phase 4).

## 2. Current picture: what is covered, what is missing

| Area | Covered (assertions read in earlier audits; unit/registry level, fakes) | Missing |
|---|---|---|
| Payload, primitives, messages, strict decoding, fuzz | yes, both platforms, shared vector (one positive handshake + invalid points) | second positive vector (repair, long non-ASCII name, upper-case id, check code with leading zero); shared negative corpus; version-digit edge forms `v=0`, `v=1x`, `v=` (not found by search: UNKNOWN whether covered); oversize inputs (B-07) |
| State machines (Mac responder, Android initiator) | modes, rejects, replay/order, timers, invalidation, negatives of M2.2, fault injection | a run of **both** state machines against the shared vector's bytes (they are tested only against a peer built from their own platform's core) |
| Trust Registry | create/refresh/replace, compare-and-set, rollback, Forget, O-1 | nothing important at registry level |
| Trust transactions | ordering, lock, races (Android), effects order, Forget vs commit (both) | wiring in the coordinators |
| Coordinators | none | pin → M6 → handover order, handover failure, Finishing watchdog, cancellation, duplicate frames, window close, sleep/lock observers, late messages after Forget, Android Forget failure branch (session end, message), coordinator Forget during Finishing |
| Cross-platform | shared vector only | state-machine replay of the vector, shared message corpus, Mac-rendered QR decoded by the Android decoder |
| Diagnostics / sensitive data | notifications never carry the code | logs, diagnostics events, state objects |
| Hardware | none recorded | everything in section 5 |

## 3. Classification of the gaps

### 3.1 Testable without any production change (existing architecture is enough)

| ID | Test | Platform | Basis for feasibility |
|---|---|---|---|
| U1 | The real Mac responder and the real Android initiator **each driven with the shared vector's inputs** (injected `random`, identity key and `sign` returning the vector's signature) and compared with the vector's expected records and Done MACs | both | the responder takes `now`, `random`, `identityKey`, `sign` as closures (VERIFIED); the initiator takes `identityKey`, `sign`, `random: SecureRandom` (VERIFIED), a deterministic `SecureRandom` subclass is test code. The call order of the randomness must be read first (INFERRED feasible) |
| U2 | Version and shape edge forms of the scanner (`v=0`, `v=1x`, `v=`, empty, duplicates) | both | scanner is pure |
| U3 | Oversize inputs: a one-megabyte scan string; Android `readQrLine` with an over-long line | both (Android line reader exists, Mac side to check) | pure functions; B-07 |
| U4 | Shared **scan** negative corpus: one JSON of inputs with hand-authored expected classification, read by both platforms | both | a new data file under `protocol/test-vectors/`, hand-authored from the specification (not generated from either implementation, to avoid circularity) |
| U5 | Shared **message** corpus (encoded lines, valid and mutated, with expected accept/reject) | both | same; a larger file; hand-authored |
| U6 | Log-hygiene source scan: no log or diagnostics call in the QR files names `ps`, `pid`, the URI, keys, MACs or the code | both | a test that reads source files from the repository root (the vector tests already do); it is a **source scan**, not a behaviour test, and is labelled as such |
| U7 | Diagnostics events recorded by the QR path contain no secrets | both | only if the diagnostics recorder can be injected: UNKNOWN (`BridgeyDiagnostics` is created inside both coordinators) → treat as seam-dependent unless U6 is judged enough |
| U8 | Second positive vector (repair, 64-byte non-ASCII name, upper-case Mac id, leading-zero code) checked by both platforms | both | needs the Python reference run to produce the values (owner decision D3); otherwise skip |

### 3.2 Needs a new production seam (owner decision; I recommend at most one)

| ID | Test | Why it needs a seam | Recommendation |
|---|---|---|---|
| S1 | **"No M6 without a pin; hand-over only after M6"** (phone side order: commit → M6 → Finishing → handover; a failed commit stops everything) | the order lives in `runQrHandshake`'s write branch (`PairingCoordinator.kt` ~4629–4637), not reachable from a test | the optional `QrPhoneFinish` of M2.3b: a ~20-line move of those four calls into a unit with injected steps. It protects a real security-ordering invariant. Describe and justify separately before doing it |
| S2 | Coordinator-level Forget during Finishing / ConfirmReplace, the Android Forget failure branch (`endSession`, failure message), window close = Cancel, observers, duplicate camera frames, cancellation | `PairingCoordinator`/`Session`/sockets/timers are not constructible in a JVM test (Android Context, `SystemClock`, sockets) | **do not build seams for these.** The trust part is already covered; the rest is glue best checked by hardware and review. Building a fake transport and clock for a 5,300-line class would be the over-engineering the owner wants to avoid |
| S3 | Loopback TCP integration of the real coordinators | needs real `NWListener` on the Mac and the Android coordinator (needs a Context) | not possible without `androidTest` or heavy seams; **replaced by U1 plus the hardware pass H1** |

### 3.3 Needs a real device (cannot be claimed otherwise)

| ID | Scenario |
|---|---|
| H1 | Real Mac ↔ real S23, full QR pairing from the Mac window (scan, code compare, accept, `features.update`, connected) |
| H2 | Forget during each phase (LOCKED, confirm, Finishing), then pair again; Forget while connected, then reconnect attempt |
| H3 | Repair/replace flow with another key, and the replace confirmation |
| H4 | Interruptions: Wi-Fi off on the phone, app killed, Mac sleep, screen lock, window closed, at each step; no leftover listener or pin on one side (B-03 half-state) |
| H5 | Mac-rendered QR scanned by the real camera in realistic light (P2-3 on hardware) |
| H6 | Sleep clock and `com.apple.screenIsLocked` delivery (observers at `Pairing.swift` ~3062–3073) |
| H7 | A failed persistence on a real device (cannot be induced easily; leave UNKNOWN, noted as such) |
| H8 | Endurance: 50 pairings and Forgets, no leak or stuck listener |

## 4. Priority

Priority follows the owner's order; within it, value per effort.

| P | Group | Items | Value |
|---|---|---|---|
| 1 | Security invariants and trust boundary | U1 (both state machines against independent vector bytes), S1 (pin-before-M6 order, if approved), U6 (secrets not logged) | high: they can catch a real regression; U1 is cross-implementation evidence |
| 2 | Pairing lifecycle and coordinators | covered at unit level; remainder is S2, assigned to H1–H4 | medium; hardware |
| 3 | Forget and revocation | covered at trust level both platforms; the Android coordinator failure branch only by H2/review | medium; hardware |
| 4 | Android ↔ macOS integration | U1, U4, U5, U8 (shared data), H1, H5 | high for interoperability |
| 5 | Error and boundary scenarios | U2, U3 | low–medium, cheap |
| 6 | Parser/input robustness | U3, differential corpus U4/U5 | low–medium |

Deliberately not planned: P3 items of the old audit that need decisions first (zeroization B-04), differential fuzz,
endurance in code, and tests of the Low/Informational review findings (G-1…G-6, R-2).

## 5. Findings to watch while testing (not fixes)

- If U1 or U4/U5 reveal that the two platforms disagree on a case, that is a defect finding to report, not a test to
  adjust.
- If a proposed test needs a production change, it is described and justified first and only done after approval.

## 6. Proposed steps and size (each needs approval; nothing is started)

| Step | Content | New tests (est.) | Files | Production change | Risk |
|---|---|---|---|---|---|
| T0 | **Baseline**: full Android and macOS suites once (phase 4 command, with `-warnings-as-errors` for macOS), record per platform | 0 | report only | none | surfaces a failure in a suite I never ran, or a warning in my earlier tests |
| T1 | U2 + U3 (scan edge forms, oversize inputs) | ~8 (4 per platform) | the existing `QrPairingV1*` test files | none | low |
| T2 | U1 state machines against the shared vector | ~4 (2 per platform) | existing responder/initiator test files, maybe a small shared helper | none | medium: depends on the randomness call order; may need a vector value the JSON lacks (then I stop and report) |
| T3 | U4 + U5 shared corpora | ~6 tests + 2 JSON files | `protocol/test-vectors/` (new), both `QrPairingV1*` files | none | medium: the corpus must be authored from the spec; any disagreement between platforms is a finding |
| T4 | U6 log hygiene scan (and U7 only if the diagnostics recorder turns out to be injectable) | ~2 | new test file per platform | none | low; brittle if files move; labelled source scan |
| T5 | S1 `QrPhoneFinish` + its tests (order, failed commit stops, M6 only after commit) | ~5 | one new production unit and the `runQrHandshake` write branch | **yes, small, Android only**; separate description and approval | medium: touches the pairing coordinator; needs the diff-order review and `security-reviewer` |
| T6 | U8 second vector | ~4 | JSON + both V1 test files | none, but needs the Python reference run (D3) | medium |
| T7 | Hardware checklist H1–H8 written for the owner, no execution by me | 0 | in the report | none | n/a |
| T8 | Phase 4: full suites again and the final report, split by platform and type | 0 | `M2_4_TEST_COVERAGE_COMPLETION.md` result part | none | n/a |

Rough scope if everything but T5/T6 is approved: about 20 new tests in existing files plus two small JSON fixtures,
no production change. With T5: one small production unit. Expected order: T0 → T1 → T2 → T3 → T4 → (T5) → (T6) → T7 → T8.
T1, T2 and T4 are independent of each other.

## 7. Phase 4 (after the approved steps): how the full runs will be done

- Android: the CI task set `:app:testDebugUnitTest :core:discovery:testDebugUnitTest` with `--rerun`, JUnit XML counts
  per class summed per package; `lint` and `assemble` are not part of this task.
- macOS: `swift test -Xswiftc -warnings-as-errors` (as CI), counts from the XCTest log.
- Reported by platform and by type: unit (pure functions, state machines), registry/storage, trust transactions
  (fakes), shared-vector tests, source scans, and a separate list of hardware scenarios marked **not run**.
  Tests that use fakes (`FlakyPreferences`, injected clocks, `persist:` stubs) are labelled as such; hardware scenarios
  are never reported as verified.

## 8. Decisions needed

| # | Question | Recommendation |
|---|---|---|
| D1 | Approve T5 (`QrPhoneFinish`, small Android production change)? | Yes, only for the pin-before-M6 order; separate approval after its description |
| D2 | Do not build more coordinator seams (S2, S3)? | Agree: cover by hardware (T7) |
| D3 | May I run the Python reference to produce a second vector (T6) and compare the committed JSON? | Optional; skip T6 if you prefer no regeneration |
| D4 | Hand-authored corpora (T3) acceptable, with a disagreement reported as a finding? | Yes |
| D5 | Start with T0 (full suites) to get an honest baseline before adding anything? | Yes |

## 9. State

HEAD `74550de`, branch `feature/multi-mac-attention`; no commit, stash, reset or branch change; the 51 entries
preserved; this report is the only new file; nothing was built or run. Stopped for the owner's decision.

## 10. T0 result (2026-12-06, interim, work stopped here on a problem)

| Run | Command | Result |
|---|---|---|
| Android `:app` | `gradlew -p android :app:testDebugUnitTest :core:discovery:testDebugUnitTest --rerun` | **1008 tests, 98 classes, 0 failures, 0 skipped** (JUnit XML, fresh) |
| Android `:core:discovery` (module at `platform/android/discovery`) | same command | **11 tests, 3 classes, 0 failures, 0 skipped** |
| macOS plain | `swift test` | **1056 tests, 0 failures** (XCTest log; CoreData/AddressBook XPC noise from the sandbox is printed but no test failed) |
| macOS as CI | `swift test -Xswiftc -warnings-as-errors` | **build fails, no test ran** |

The `-warnings-as-errors` failure is **not caused by any M2.x change**: the same build on a clean `git archive HEAD`
copy (`swift build --build-tests -Xswiftc -warnings-as-errors`) fails with the same four errors
(`NotchOverview.swift:945` deprecated trailing-closure matching, `Pairing.swift:8` missing `@preconcurrency` for
`UserNotifications`, `Pairing.swift:791` and ~`5425` weak/strong capture of `self`), plus warnings in
`MediaRemoteView.swift`, `MediaRemoteController.swift`, `NotchIsland.swift`. None of the lines is in code changed by
this work. Probable cause: a stricter toolchain here than in CI (Xcode with SDK 27.2, new build system): UNKNOWN
whether CI itself is green. My new Mac tests/sources produced no error of their own (the build stopped before the
test target, so that is **not proven**). Not fixed, by rule.

### 10.1 Open item after T0 (owner decision 2026-12-06)

The `-warnings-as-errors` macOS build was analysed in `M2_4_T0B_CI_BASELINE.md`: the failure exists at a clean
`HEAD` on this toolchain, none of it is in M2.x code, and whether CI itself is green is **UNKNOWN**. It is left open
on purpose and tracked as backlog item REL-28. Every macOS number in this report therefore means "without
`-warnings-as-errors`"; none of it claims CI parity.

## 11. What was done

| Step | Result |
|---|---|
| T0 baseline | Android 1008 + 11 tests, macOS 1056, all green without `-warnings-as-errors`; the flagged macOS build fails on old code at HEAD (section 10, `M2_4_T0B_CI_BASELINE.md`, backlog REL-28) |
| T1 parser edges, huge inputs | **done**, +4 Android, +3 macOS; no disagreement between platforms |
| U1 vector replay through the state machines | **completed on both platforms** after the owner approved the injectable ephemeral key (see section 13 and `M2_4_U1_FULL_HANDSHAKE_REPLAY.md`): Android 7 tests, macOS 8 tests (the 3 earlier partial tests were replaced); security review `M2_4_U1_SECURITY_REVIEW.md`, **APPROVED WITH CONDITIONS**. This row replaces the earlier "partial, +3 macOS, 0 Android" |
| T3 shared corpora | **done**: new `protocol/test-vectors/qr-pairing-v1-corpus.json` (51 scan cases, 87 message cases, hand-authored from the specification), +5 tests per platform; **both platforms agree on all 138 cases** |
| T4 log hygiene | **done** as a source scan, +3 per platform; no log statement of the QR code names a secret |
| T7 hardware checklist | written and extended (section 15), **not executed** |
| T8 final full runs | section 12 |
| Not done by decision | T5 (`QrPhoneFinish`), T6 (second vector), further coordinator seams |

No production code was changed in this task.

## 12. Final test run (T8), by platform and type

| Platform | Command | Result |
|---|---|---|
| Android `:app` | `gradlew -p android :app:testDebugUnitTest :core:discovery:testDebugUnitTest --rerun` | **1020 tests, 100 classes, 0 failures, 0 skipped** (T0: 1008; +12 = V1Test 3, Phase2 1, Corpus 5, LogHygiene 3). **Before U1; the final count is 1027, see 12.1** |
| Android `:core:discovery` | same | **11 tests, 0 failures** (unchanged) |
| macOS | `swift test` (without `-warnings-as-errors`) | **1070 tests, 0 failures** (T0: 1056; +14 = V1Tests 3, VectorReplay 3, Corpus 5, LogHygiene 3). **Before U1; the final count is 1075, see 12.1** |
| macOS as CI | `-Xswiftc -warnings-as-errors` | not re-run; fails on old code at HEAD (REL-28). None of the new files produced a compiler warning in any build log (checked per step) |

### 12.1 Final recorded counts after U1 (historical; from `M2_4_U1_FULL_HANDSHAKE_REPLAY.md` §6, not re-run)

| Scope | Final recorded result |
|---|---|
| Android `:app` | **1027 tests, 101 classes, 0 failures, 0 skipped** (+7 for `QrPairingVectorReplayTest`) |
| Android `:core:discovery` | **11 tests, 0 failures** |
| Android targeted QR and trust tests | 117 tests, 0 failures |
| macOS full `swift test` (without `-warnings-as-errors`) | **1075 tests, 0 failures** (+5 net: the 3 partial replay tests became 8) |
| macOS targeted QR and trust tests | 140 tests, 0 failures |
| macOS as CI (`-warnings-as-errors`) | build fails on old code at HEAD (REL-28); not re-run |

These are the final numbers of this report. They are recorded results from earlier runs; nothing was executed to
produce them in the documentation task.

By type, for the QR-related tests (the other ~1,000 tests per platform are outside this task and not classified here):

| Type | Tests |
|---|---|
| Unit, pure functions and state machines (real production code, no fakes beyond injected clock/randomness/key closures) | `QrPairingV1*`, `QrPairingInitiatorTest`, `QrPairingResponderTests`, the T1 tests, `QrPairingVectorReplayTests` (Mac) |
| Registry / storage level (fake persistence: `FlakyPreferences`, `persist:` stubs) | `ReplacePinRollbackTest`, `ForgetReliabilityTest`, `MacTrustRegistryTests` |
| Trust transactions with recording effects (fakes) | `TrustTransactionsTest`, `QrPairingCompletionTests` |
| Cross-platform shared data (same file, two implementations) | whole-handshake vector tests; new corpus tests `QrPairingCorpusTest(s)` |
| Source scan (a static check run as a test, **not** a behaviour test) | `QrLogHygieneTest(s)` |
| Integration (real coordinators, sockets, timers) | **none** |
| Hardware | **none run** |

## 13. Finding about the vector replay (U1), needs your decision

> **Resolved (2026-12-06).** The owner approved the minimal production change (an injectable ephemeral key source:
> macOS `ephemeralKey`, Android `QrInitiatorValues` with `fresh`, secure defaults kept). The full replay M1–M6 now
> exists on both platforms and was reviewed; see `M2_4_U1_FULL_HANDSHAKE_REPLAY.md` (results, limits) and
> `M2_4_U1_SECURITY_REVIEW.md` (APPROVED WITH CONDITIONS). The text below is kept as the record of the finding as it
> stood before that decision; statements that U1 is partial or unresolved are superseded.

**What I found.** The responder (`QrPairingResponder.receiveInit`) creates its ephemeral key with
`P256.KeyAgreement.PrivateKey()` inside the method; the Android initiator creates its own with
`KeyPairGenerator.getInstance("EC")` in a property initialiser. Neither can be given the reference vector's ephemeral
key (the injected `random` only supplies `pid`, `ps` and the nonce). So M2/M3 and everything after cannot be
reproduced from the vector through the real state machines.

**What I did instead (no production change, +3 macOS tests).** With the vector's randomness and identity, the real
responder (1) produces exactly the vector's URI, (2) accepts the vector's M1, whose binder was computed by the
independent Python reference (this checks the responder's context, binder key schedule and handshake id handling
against the reference), answers with the vector's Mac nonce and a valid P-256 point, (3) refuses every single-byte
change of the binder, another handshake id, and another `pid`. Android has **no** equivalent: its M1 contains its own
random ephemeral key, so its binder cannot be compared with the vector.

**What stays unverified against the independent reference:** the assembly of M2–M6, the transcripts `T_2`…`T_4`, and
the signatures inside the two state machines. The primitives and the transcript are checked by the whole-handshake
vector tests that use the core functions, and the state machines are checked against a peer (`QrTestPhone`, the test's
`TestMac`) written from the same understanding; this is the circularity the owner asked to avoid.

**Proposed production change (NOT made; needs approval):** one injectable source of the ephemeral key per side:
- Mac: `QrPairingResponder.init(..., ephemeralKey: @escaping () -> P256.KeyAgreement.PrivateKey = { P256.KeyAgreement.PrivateKey() })`, used where `receiveInit` now calls the initialiser.
- Android: `QrPairingInitiator(..., ephemeralKeyPair: () -> KeyPair = <the current KeyPairGenerator call>)`, used by the `ephemeral` property.

Production behaviour is unchanged (the default is today's code); the change is two constructor parameters. Justification:
it is the only way to replay M2–M6 of the reference vector through the real state machines (a test that needs it:
`both state machines produce the vector's records and Done MACs`). Cost: small, touches the pairing handshake code,
so a diff review and `security-reviewer` (you start it) are advised. Benefit: closes the circularity for the
state-machine glue; the primitives are already covered. My recommendation: worth doing, but as its own approved step
after the owner has seen this finding; it does not block anything else.

## 14. Verified and open (an honest statement)

**Verified by automated tests that were run (fakes and injected clocks named in section 12):**
- QR payload parsing: exact grammar, 138 shared cases, version forms, megabyte-sized inputs, identical on both platforms.
- Strict message decoding: shared corpus incl. bounds (record 17–512 bytes, exact sizes), key sets, versions, escapes,
  non-ASCII/control characters, BOM; identical on both platforms.
- Both state machines (Mac responder, Android initiator) replayed M1–M6 against the independent reference (full U1; limits in
  `M2_4_U1_FULL_HANDSHAKE_REPLAY.md` §4: one positive vector, signature oracle, bit-flip negatives, unaudited reference).
- The protocol core and both state machines (with a peer from the same core), negative M3/M4 cases, timers, modes.
- Trust Registry create/refresh/replace, compare-and-set, rollback on a failed write (O-1), Forget (B-01/B-02), and
  the trust transactions in the coordinators (through the extracted units).
- No direct log statement of the QR code names a secret (source scan).
- Android readQrLine bound: exactly 65,536 bytes before the newline is a line, one more is not.

**Open, and not claimed:**
- The coordinators' glue (pin → M6 → hand-over order, Finishing watchdog, cancellation, duplicate frames, window close,
  sleep/lock observers, late messages after Forget on Android, the Android Forget failure branch): no test; hardware only.
- The state-machine assembly against the independent reference is now covered for the pure state machines by U1; its limits stay
  open (single positive vector, signing is an oracle, bit-flip negatives show integrity only, the reference has had no
  independent cryptographic audit).
- The Mac side's line-length bound (65,536) is enforced inside the session read buffer (`Pairing.swift`), not in a
  testable function; only Android's is tested.
- A second reference vector (T6, not approved), Mac-rendered QR decoded by the Android decoder.
- Everything on a real device (section 15), real `SharedPreferences` failure behaviour (G-4), Keychain failure.
- CI parity with `-warnings-as-errors` (REL-28).
- The independent cryptographic review. Open items R-1/F-1, A-1 and G-1…G-6 were not touched.
- The source scan is a static check; it cannot see a secret reaching a log through a helper or `toString`.

**Corrections made during the work (transparent):** two of my own corpus expectations were wrong and were fixed,
neither was a platform disagreement: `"v":1 ,` (a space after the number is printable ASCII and valid JSON; both
platforms accept it) and the byte-order mark (Foundation's `JSONSerialization` drops U+FEFF when reading the file, so
the BOM is tested in code instead). My first log detector flagged the word `message` inside a string literal; it now
looks only at identifiers and interpolated expressions.

## 15. Hardware checklist (T7, for the owner; nothing here was run)

> Extended 2026-12-06 (documentation closure): key-protection checks (15.2), persistence checks (15.3), the owner's
> decision on the test environment (15.1) and the separation from the Durable Forget work (15.4) were added after
> `M2_4_FINAL_CLOSURE_AUDIT.md`. **No item in this section has been executed.** A prepared checklist is not a test result;
> no hardware protection level and no persistence result is claimed anywhere in this document.

Use the S23 Ultra (Android 16) and the M4 Mac with a debug build from `./build.sh`. Record the build names. For each
item write PASS / FAIL / note. A scenario is "verified" only after it was run on the devices.

| ID | Steps | PASS when |
|---|---|---|
| H1 | Mac: open the QR pairing window; phone: scan; compare the check code; accept on the Mac | both show paired; the Mac lists the phone, the phone lists the Mac; messages flow (clipboard or ping); no error text |
| H2 | Repeat H1 and press Forget on the **phone** during each phase: while scanning, at the check code, right after accepting (Finishing); then Forget on the **Mac** during the same phases | the pairing ends cleanly, neither side shows the other as connected, no pin remains where Forget was pressed, a new pairing works |
| H3 | Forget while connected, then try to reconnect from the other side | the forgotten side refuses; the other side shows "forgotten there" / not connected; re-pair works |
| H4 | Repair flow: pair, reset the phone identity (or use the replace path), scan a repair code | the replace confirmation appears; after confirming the Mac pin is the new key; per-device settings reset as designed |
| H5 | Interruptions at each step: phone Wi-Fi off, phone app killed, Mac sleep, Mac screen lock, close the QR window | no pin on one side only (note B-03 half-state if it appears), no stuck listener, the Mac offer is invalid after sleep/lock, a new offer works |
| H6 | Scan the Mac-rendered code with the real camera in dim and bright light and at an angle | scans within a few seconds, wrong/other codes show "not a Bridgey code" |
| H7 | A failed persistence on a real device (disk full / locked Keychain) | cannot be induced safely; leave **UNKNOWN**, do not claim |
| H8 | 50 pair-and-forget cycles | no growth in connections or crashes, offer lifetime and listener normal |
| H9 | Late messages after Forget on Android: forget while the Mac keeps sending (clipboard, notification) | nothing from the forgotten Mac is processed after Forget (this also settles the gate that the review left UNKNOWN) |

### 15.1 Test environment: owner decision (2026-12-06)

The earlier closure audit and backlog HW-23 required an isolated environment (a separate Mac account or test Mac and a
separate test phone). **The owner decided not to create one: the hardware tests run directly on the live, normally paired
devices.** This replaces the isolation requirement for this checklist (HW-23 itself is a backlog item outside the
repository and was not edited; the owner may update it). Consequences, recorded so that nobody is surprised:

- The test builds share the production identifiers: the debug APK has the production `applicationId`
  (`dev.bridgey.android`), the Mac build the production bundle id and the Keychain service `dev.bridgey.mac.trust` (REPORT of HW-23; the
  exact values must be **read from the installed builds and recorded** as evidence, not assumed). The tests therefore act on the
  real trust registry, the real pairings and the real identity keys.
- Destructive steps (Forget, repair/replace, 50 cycles, any Reset Identity) change real pairings. Forget and re-pair are
  recoverable by pairing again (per-device settings of the forgotten device are lost). **Reset Identity is not part of
  this checklist**: it replaces the identity key and invalidates every pairing, and an Android Keystore key is never
  backed up (REPORT, `IdentityKey.kt` comments). It is run only if a test cannot proceed without it, and only after
  the owner agrees at that moment.
- Before the first destructive step record the starting state: the paired devices and their names on both sides, the
  protection levels (15.2), the build names (`./build.sh` manifests), so that the state can be restored by hand.
- Order: non-destructive first: the key-protection reads (15.2) and the restart checks P1–P4 (15.3) on the **existing**
  pairing; the camera scan quality of H6 can be checked up to the "already paired" message without changing anything.
  Because the devices are already paired, **H1 (a new pairing) is itself destructive on the live pair**: it needs a Forget
  on one side first (mode `new` refuses a Mac that is already pinned), so H1 starts the destructive group. Then H4, H2, H3,
  P5, H5, H9, and H8 last. Do not claim a destructive result without the evidence listed below.
- What is **not** verified by running on live devices: that test state cannot touch production state (it can; this is
  the accepted risk), so no isolation property may be claimed from these tests.

### 15.2 Key protection checks (non-destructive; run first)

Record, for each check: device model, OS version, app build name and version, the **identity key identity** (the
SHA-256 fingerprint of the identity public key, never key material), the log or UI evidence with its timestamp, and
PASS / FAIL / UNKNOWN. **Do not infer hardware backing from the device's capability**: an M4 Mac has a Secure Enclave
and a phone has a TEE, but the key may still be a software key (a legacy identity is never migrated, B-05).

| ID | Check | How it is observed (from the code, not yet measured) | Result |
|---|---|---|---|
| K1 | The Mac identity protection level | the app logs `IDENTITY loaded protection=<secureEnclave\|software>` at startup (`Pairing.swift` ~6731) and exposes `identity.protection` | **UNKNOWN until read** |
| K2 | Is the existing Mac identity Secure Enclave-backed or software-backed | follows from K1 for the identity actually loaded; if `software`, note the reason as far as the app says (legacy identity, or no Secure Enclave) | **UNKNOWN until read** |
| K3 | The Android Keystore security level of the actual identity key | the app logs `IDENTITY loaded securityLevel=<…>` (`IdentitySecurityLevel`: `STRONGBOX`, `TRUSTED_ENVIRONMENT`, `UNKNOWN_SECURE`, `SOFTWARE`; API 31+ names the level, older releases only say "inside secure hardware"); StrongBox is deliberately not requested (`IdentityKey.kt`) | **UNKNOWN until read** |
| K4 | The evidence record for K1–K3 | one row per device with the fields above | **not started** |

### 15.3 Persistence checks (reconnect and revocation across restarts)

Prerequisite: H1 has produced a working pairing. The destructive items (P5) run on the live pairing per 15.1.

| ID | Check | PASS when | Destructive |
|---|---|---|---|
| P1 | Reconnect after an Android app **process restart** (force stop, then launch) | the phone reconnects to the paired Mac without re-pairing; the pin is still there | no |
| P2 | Reconnect after a **Mac app restart** (quit and relaunch), and after a **Mac restart** (reboot, after the first unlock) | the pairing and the connection return; the Keychain pin is still there | no |
| P3 | Reconnect after an **Android restart** (device reboot) | the phone reconnects after unlock; the pin survives | no |
| P4 | After P1–P3, features still work (a clipboard or ping message) | message delivered both ways | no |
| P5 | **Forget/revocation persistence:** Forget on one side, then restart the app, then restart the device, on the forgetting side and on the other | after every restart the pin is still gone on the forgetting side and a reconnect is refused; the other side shows the device as not connected / "forgotten there"; nothing returns | **yes** (real pairing; re-pair afterwards) |

### 15.4 Separation from the Durable Forget work

The branch `integration/durable-forget` (HEAD `32ca147`) holds a separate Forget implementation with its own hardware plan
(`plan/specs/durable-forget-hw-verification.md`, backlog HW-5 and HW-24). It is **not** an ancestor of this branch's HEAD
and its code is not in this working tree (REPORT of the closure audit, verified there). This checklist tests only the
Forget of **this branch** (the local Forget with the B-01/B-02 fixes).

- Do not merge, cherry-pick, compare in depth or combine results of the two. Label every H2, H3 and P5 result
  "feature/multi-mac-attention local Forget" and never as Durable Forget.
- The relationship between the two implementations and how they will converge is **UNKNOWN / decision pending** (owner).

## 16. State

HEAD `74550de`, branch `feature/multi-mac-attention`; no commit, stash, reset or branch change. New files: tests
`QrPairingCorpusTest.kt`, `QrLogHygieneTest.kt`, `QrPairingCorpusTests.swift`, `QrLogHygieneTests.swift`,
`QrPairingVectorReplayTests.swift`; data `protocol/test-vectors/qr-pairing-v1-corpus.json`; extended
`QrPairingV1Test.kt`, `QrPairingPhase2Test.kt`, `QrPairingV1Tests.swift`. Everything else in the working tree is
unchanged from before this task. (Section 13's decision was taken: U1 is completed, see the U1 reports. Later work added
`QrPairingVectorReplayTest.kt` and the two U1 production changes.)
