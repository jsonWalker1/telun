# M2.4 — Final test-coverage closure audit

> **Update 2026-12-08.** The counts and the Forget tests in this document describe the tree **before** the integration with Durable Forget. In the integrated tree the suites have Android 1098 and macOS 1152 tests, 0 failures, and several Forget rollback tests were removed as superseded (list in `DURABLE_FORGET_INTEGRATION.md` section 5).

Date: 2026-12-06. **Read-only audit.** Nothing was implemented, built, run, committed, stashed, reset, cleaned or
branch-switched; no file other than this report was created or changed. No test was re-run: every test number below is
**report-derived** (copied from the named report), not executed during this audit.
Source labels: **VERIFIED** (read or searched in the repository during this audit), **REPORT** (stated by a report,
not re-checked), **ASSUMPTION**, **UNKNOWN**.

## 1. Executive conclusion

**COMPLETE WITH DOCUMENTATION CONDITIONS.**

- The agreed M2.4 work (T0, T1, U1, T3, T4, T7, T8) was performed to the extent the reports claim, and the U1 production
  change is present in the working tree exactly as described. As a *test-coverage phase for what automation can reach*
  it is complete.
- It is **not** evidence that the protocol, the key storage or the platforms are secure on real devices: no hardware test
  has run, no key-protection level has been read from a device, the Python reference and the protocol have had no
  independent cryptographic audit, and none of the U1 or earlier reviews was done by an independent reviewer (they were
  done by the same session that wrote the code).
- Documentation conditions outstanding (section 3): one unresolved overstatement in the U1 report, one limitation that is
  only in the review, one stale statement, one rule recorded only in a report, and a **stale M2.4 coverage report**
  (its final counts and its U1 status were overtaken by the later U1 work).
- The T7 hardware checklist is a **prepared checklist, not an executed test**, and it has gaps for the next phase
  (section 7).

## 2. M2.4 task-by-task status

| Task | Agreed | Status | Evidence (location) | Notes |
|---|---|---|---|---|
| T0 baseline, full suites | yes | **Done** (REPORT) | `M2_4_TEST_COVERAGE_COMPLETION.md` §10 | Android 1008 + 11, macOS 1056, 0 failures; the `-warnings-as-errors` macOS build fails (see T0b) |
| T0b CI baseline | follow-up | **Done as diagnosis; result UNKNOWN** | `M2_4_T0B_CI_BASELINE.md` §1, §8; backlog REL-28 | CI result not obtainable (private repo, `gh` not authenticated); left open by the owner (VERIFIED: REL-28 is an unchecked item at `plan/backlog.md:178`) |
| T1 parser edge cases, huge inputs | yes | **Done** (REPORT) | coverage report §11 | +4 Android, +3 macOS; platforms agree |
| U1 full handshake replay | yes | **Done on both platforms** (REPORT) | `M2_4_U1_FULL_HANDSHAKE_REPLAY.md` | the earlier "partial" state in the coverage report was superseded (see discrepancies) |
| T3 shared corpora | yes | **Done** (REPORT) | coverage report §11, `protocol/test-vectors/qr-pairing-v1-corpus.json` (VERIFIED present, untracked) | 51 scan + 87 message cases; both platforms agree on all 138 |
| T4 secret/logging checks | yes | **Done as a source scan, not a behaviour test** (REPORT) | coverage report §11, §14 | +3 per platform |
| T7 hardware checklist | yes | **Prepared, not executed** | coverage report §15 | nine items H1–H9, none run; gaps in section 7 |
| T8 final full runs | yes | **Done twice** (REPORT) | coverage report §12 (before U1), U1 report §6 (after U1) | the later numbers are the final ones |
| T5 `QrPhoneFinish`, T6 second vector, more coordinator seams | not approved | **Not performed, by decision** | — | not a gap in M2.4; remains open coverage |

Not performed and not claimed anywhere: any hardware run, any Android-to-Mac pairing between real devices, any TLS work.

## 3. U1 security-review conditions

The U1 review (`M2_4_U1_SECURITY_REVIEW.md` §8) set three conditions. Status:

| # | Condition | Status | Where, exactly | Proposed correction (not applied) |
|---|---|---|---|---|
| 1 | Correct the claim that every observable value is independently verified; separate real comparisons from echoes | **OUTSTANDING** | `M2_4_U1_FULL_HANDSHAKE_REPLAY.md` line 11 still says "every observable cryptographic value equals the reference's". The table in §3 (lines ~82–100) is accurate and marks the echoes as CONSISTENCY | replace the sentence by "...every observable cryptographic value **except the injected inputs** (ephemeral keys, nonces, `pid`, handshake id, which are echoes) equals the reference's" |
| 2a | Document: one positive vector | **Done** | U1 report line ~136 | – |
| 2b | Document: signature oracle | **Done** | U1 report line ~131 | – |
| 2c | Document: Python reference not independently audited | **Done** | U1 report lines ~139–141 (reproduced, not audited; shared author B-10) | – |
| 2d | Document: bit-flip negative tests | **PARTLY** | the U1 report lists the negative tests (table ~105–116) but never says they exercise AEAD and MAC integrity rather than a wrong signature inside a valid record; that limit is only in the review (U-4, §6) | add one sentence after the negative-test table with the U-4 wording |
| 2e | Note: no independent security reviewer for U1 | **PARTLY / stale** | U1 report §7 still says "The review was not started"; the review now exists, and states that it was done by the same session and is not independent | update §7 to say the review was done (`M2_4_U1_SECURITY_REVIEW.md`), by the main session, not by the security-reviewer agent |
| 3 | Record as a standing review requirement that `PairingCoordinator.kt` and `Pairing.swift` keep using secure defaults (no `fresh`, `ephemeralKey` or custom `random` at the production call sites) | **PARTLY** | recorded only in the review (§3 U-1, §8 item 3, line ~162). It is not in `AGENTS.md`, `CLAUDE.md`, `SECURITY.md` or `docs/QR_PAIRING_V1.md` (VERIFIED by `rg`: no match) | put the rule in one persistent place the owner chooses (for example `docs/qr-pairing-v2/README.md` or the security-sensitive-areas part of `AGENTS.md`): "In any diff touching `PairingCoordinator.kt` or `Pairing.swift`, check that `QrPairingInitiator(` and `QrPairingResponder(` are built without `fresh`, `ephemeralKey` or a custom `random`" |

**Production state checked against the report (VERIFIED):** `git diff HEAD` of the two files is 25 insertions and 5
deletions: `QrPairingInitiator.kt` (the `QrInitiatorValues` class, the `fresh` parameter, three initialisers now read from
it) and `QrPairingResponder.swift` (the `ephemeralKey` property, the defaulted init parameter, `let macKey = ephemeralKey()`).
It matches the diff printed in the U1 report. The only production constructions are `PairingCoordinator.kt:4506`
(arguments: payload, mode, ids, name, key, `sign`, `pinned`) and `Pairing.swift:2830` (device id, name, identity,
sign, `pinnedDevice`, `isRepairable`): neither passes the new parameters or `random`.

## 4. Actual repository state

| Item | Value | Source |
|---|---|---|
| Branch / HEAD | `feature/multi-mac-attention` / `74550de` ("docs(agents): add the standard Engineering procedure…", 2026-12-05) | VERIFIED; matches the expected reference values |
| Commits made during the M2.x work | none besides `74550de` (made earlier on explicit permission) | VERIFIED (`git log` unchanged) |
| Working tree | **62 status entries: 41 modified, 21 untracked** | VERIFIED |
| Status counts across the reports | 44 → 50 (M2.3c) → 51 (M2.3f) → 59 (M2.4 tests) → 62 (U1) | REPORT; the final 62 agrees with `git status` now |

QR/M2-related modified files (VERIFIED): `DeviceCore.kt` (Android), `PairingCoordinator.kt`, `AppState.kt`,
`QrPairingInitiator.kt`, `MultiDeviceCoreTest.kt`, `QrPairingInitiatorTest.kt`, `QrPairingPhase2Test.kt`, `QrPairingV1Test.kt`,
`DeviceCore.swift`, `MacTrustRegistry.swift`, `Pairing.swift`, `QrPairingResponder.swift`, `MacTrustRegistryTests.swift`,
`QrPairingResponderTests.swift`, `QrPairingV1Tests.swift`.
QR/M2-related untracked (VERIFIED): `TrustTransactions.kt`, `QrPairingCompletion.swift`, tests `FlakyPreferences.kt`,
`ForgetReliabilityTest.kt`, `ReplacePinRollbackTest.kt`, `TrustTransactionsTest.kt`, `QrLogHygieneTest.kt`,
`QrPairingCorpusTest.kt`, `QrPairingVectorReplayTest.kt`, `QrLogHygieneTests.swift`, `QrPairingCompletionTests.swift`,
`QrPairingCorpusTests.swift`, `QrPairingVectorReplayTests.swift`, `QrTestPhone.swift`, the corpus
`protocol/test-vectors/qr-pairing-v1-corpus.json`, and the whole folder `docs/qr-pairing-v2/` (24 files before this report, 25 with it).
About 26 of the 41 modified entries belong to other work streams (notifications, media, diagnostics, features, docs):
they predate this work and were not examined or touched (REPORT of the first M2 session; ASSUMPTION for the exact
split, since I did not diff each).

**Consequence worth stating:** all QR V1 hardening (B-01/B-02 Forget fixes, O-1 rollback, the trust seams, U1) and all
the tests exist **only as uncommitted changes** in a working tree that also contains unrelated work. Nothing in this
audit changed that.

## 5. Recorded test results (report-derived; nothing re-run here)

| Scope | Count | Source |
|---|---|---|
| Android targeted QR and trust tests | **117 tests, 0 failures, 0 skipped** | U1 report §6 |
| Android full `:app` | **1027 tests, 101 classes, 0 failures, 0 skipped** (before U1: 1020) | U1 report §6; coverage report §12 for 1020 |
| Android `:core:discovery` (module at `platform/android/discovery`) | **11 tests, 0 failures** | U1 report §6; coverage report §10/§12 |
| macOS targeted QR/trust/identity tests | **140 tests, 0 failures** | U1 report §6 |
| macOS full `swift test` (without `-warnings-as-errors`) | **1075 tests, 0 failures** (before U1: 1070; at T0: 1056) | U1 report §6; coverage report §10, §12 |
| macOS as CI (`-Xswiftc -warnings-as-errors`) | **build fails, no test ran**; reproduced on a clean `git archive HEAD` copy (4 errors in `Pairing.swift` 8/791/~5432 and `NotchOverview.swift` 945); no warning in any new M2.x file | `M2_4_T0B_CI_BASELINE.md` §5–6 |
| Earlier focused sets | M2.3c Android 86 / macOS 121; M2.3f Android 98 | M2.3c and M2.3f reports |

By type (REPORT, coverage report §12): pure unit and state-machine tests; registry-level tests with fake persistence;
trust transactions with recording effects; shared-data cross-platform tests (vector, corpus, replay); source scans
(T4, plus the two U1 scan tests, which are static checks run as tests). **Integration tests with real coordinators,
sockets or timers: none. Hardware tests: none run.**

**Discrepancies between reports (not silently reconciled):**
1. `M2_4_TEST_COVERAGE_COMPLETION.md` (written 21:47) predates U1: its header says "U1 partial", §13 says full replay needs a
   production change and asks for a decision, §12 gives final counts 1020/1070 and §14 lists "Android-side U1" as open.
   `M2_4_U1_FULL_HANDSHAKE_REPLAY.md` (21:59) then closes U1 on both platforms and gives 1027/1075. The latest recorded
   numbers are the U1 report's; the coverage report was not updated.
2. U1 report §7 says the security review was not started; `M2_4_U1_SECURITY_REVIEW.md` (22:03) exists.
3. The macOS test count change at U1 is +5 net (3 earlier partial tests became 8), as the U1 report says; consistent.

## 6. Remaining limitations and backlog

All of the following remain, and none of the test results above removes them.

- **No hardware validation** of pairing, Forget, reconnect, rollback or interruption on real devices (REPORT; no record in
  the repository). A prepared checklist is not a result.
- **Identity key protection unverified on devices:** whether the owner's Mac identity is Secure Enclave-backed or a
  software key is UNKNOWN (B-05); the Android Keystore security level on the Samsung phone is UNKNOWN. Both are
  reported by the apps at load (see section 7) but nobody has recorded a value.
- **Python reference not independently audited**; shares an author with the specification and the code (B-10); no
  third-party vectors; **one positive vector** only (mode `new`).
- **No independent security reviewer** for M2.3c, M2.3f, M2.3d/g or U1: all reviews were done by the main session; the
  `security-reviewer` agent was never started (the owner starts agents). No human cryptographic review.
- **Signature oracle:** the platforms' own ECDSA signing is not compared with the reference. **Bit-flip negatives** show
  AEAD/MAC integrity, not wrong-signature handling against the reference.
- **Coordinator glue untested:** pin → M6 → hand-over order, Finishing watchdog, cancellation, duplicate frames, window
  close, sleep/lock observers, the Android Forget failure branch; late non-QR messages after Forget on Android is
  UNKNOWN; the Mac line-length bound is enforced in the session read buffer, not in a testable function.
- **Open findings, not touched:** R-1/F-1 (direct-call grant after a Forget in the window after the guard), A-1 (`apply()`
  writes), G-1…G-6, B-03, B-04, B-09 (REPORT; backlog has no entries for them: VERIFIED by absence of a matching key in
  `plan/backlog.md`, ASSUMPTION that this is intentional).
- **CI parity (REL-28):** unresolved; the backlog item is open and the repository holds no newer evidence.
- **Real `SharedPreferences` / Keychain failure behaviour** is modelled by fakes (G-4); a failed write cannot be induced
  safely on a device (H7 stays UNKNOWN).

This is a statement about test coverage and review status. It is **not** a claim that the cryptographic protocol is
secure.

## 7. Hardware validation readiness

### 7.1 The T7 checklist (`M2_4_TEST_COVERAGE_COMPLETION.md` §15) — status of every item

| ID | Scenario | Status |
|---|---|---|
| H1 | Full pairing Mac ↔ S23 from the QR window | **Outstanding** |
| H2 | Forget during each phase on each side, then pair again | **Outstanding** |
| H3 | Forget while connected, then reconnect attempt | **Outstanding** |
| H4 | Repair/replace flow with another key | **Outstanding** |
| H5 | Interruptions: Wi-Fi off, app killed, Mac sleep/lock, window closed | **Outstanding** |
| H6 | Real camera scan of the Mac-rendered code in varied light | **Outstanding** |
| H7 | A failed persistence on a real device | **Cannot be induced; stays UNKNOWN** |
| H8 | 50 pair-and-forget cycles | **Outstanding** |
| H9 | Late messages after Forget on Android | **Outstanding** (also settles the UNKNOWN gate) |

All nine are outstanding; none has an entry saying "run". Nothing here may be reported as verified.

### 7.2 Gaps in T7 for the next phase (requested by the owner)

1. **No item reads the identity-key protection level.** Needed: the Mac's `IdentityProtection` (`secureEnclave` or `software`;
   the app logs `IDENTITY loaded protection=…` at `Pairing.swift:6731` and exposes `identity.protection`, VERIFIED) and
   the phone's `IdentitySecurityLevel` (`STRONGBOX`, `TRUSTED_ENVIRONMENT`, `UNKNOWN_SECURE`, `SOFTWARE`; the app logs
   `IDENTITY loaded securityLevel=…`; API 31+ names the level, older releases only say "inside secure hardware"; VERIFIED in
   `IdentityKey.kt`). The code comments say StrongBox is deliberately not requested (VERIFIED, `IdentityKey.kt` ~83). Record
   the observed values; do not assume them.
2. **No item covers persistence across restarts** after a completed pairing: Android process kill and app restart, Mac
   relaunch and reboot, then reconnect and Forget durability (the B-01/B-02 behaviour). H5 only kills the app *during*
   pairing; H3 reconnects without a restart.
3. **No isolation warning.** Backlog HW-23 (VERIFIED by reading it) states that test builds are **not** isolated from
   production: the debug APK has the production `applicationId`, the Mac build the production bundle id and the
   Keychain service `dev.bridgey.mac.trust`, so a destructive test (Forget, Reset Identity) on a normal device
   would damage a real pairing or identity. HW-23 prescribes a separate macOS account or test Mac and a separate test phone.
4. **Relation to the "Durable Forget" stream (discrepancy to resolve, not to reconcile here).** The backlog (HW-5, HW-24) and
   `plan/specs/durable-forget-hw-verification.md` plan hardware verification of **Durable Forget** on the branch
   `integration/durable-forget` (HEAD `32ca147`; VERIFIED the branch exists and is **not** an ancestor of this HEAD; no
   `tombstone`/`forgetIncomplete`/"Durable" code is in this working tree). H2/H3 above test this branch's *local* Forget
   (with the B-01/B-02 fixes). These are different implementations of Forget touching the same files
   (`DeviceCore`, `MacTrustRegistry`, the coordinators); their hardware results must not be mixed, and the way they will be
   merged is undecided (UNKNOWN). The spec's own isolation and evidence rules (log, persistent state, state after restart)
   are a useful template for H2/H3.
5. Build rule: test builds only through `./build.sh android|macos` (project rule); the target devices are the Samsung
   S23 Ultra (Android 16) and the M4 Mac (REPORT).

### 7.3 Readiness verdict

Not ready to *start* destructive hardware tests until the isolation of 7.2(3) is arranged and 7.2(1)–(2) are added to
the checklist. Reading the protection levels (7.2(1)) is non-destructive and could be done first. No TLS work is
needed or started for this phase.

## 8. Recommended next step

1. **Small documentation task** (needs the owner's approval, since this audit was read-only): apply the corrections in
   section 3 and refresh the stale `M2_4_TEST_COVERAGE_COMPLETION.md` header, §12–§14 so that its final counts and U1
   status point to the U1 report; extend T7 with 7.2(1)–(3).
2. **Prepare the isolated hardware environment** (HW-23: a separate test Mac account or test Mac and a separate test
   phone) and **record the identity protection levels first** (non-destructive).
3. **Run T7 H1–H9 on devices**, in that order, recording PASS/FAIL/UNKNOWN per item and keeping the results apart from the
   Durable Forget stream.
4. Decide, before hardware Forget testing, how this branch's Forget work and the Durable Forget branch relate.
5. Keep REL-28 and the open findings in the backlog; do not start TLS design or implementation as part of this phase.

## 9. State

HEAD `74550de`, branch `feature/multi-mac-attention`; no commit, stash, reset, clean or branch change; 62 status entries
unchanged by this audit; no build or test was run; this report is the only file created.
