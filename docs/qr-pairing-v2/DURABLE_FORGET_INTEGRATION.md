# Integration of the M2.x work with Durable Forget (analysis, merge, tests, review)

Date: 2026-12-08. Nothing was committed, stashed, reset or switched in the owner's working tree (branch `spike/hw-key-auth-window`, 65 uncommitted entries unchanged). The integration was done in a separate **git worktree** (detached at `32ca147`, the tip of `integration/durable-forget`) with uncommitted changes, so no commit exists and the owner's WIP is untouched. Labels: VERIFIED (run or read this session), INFERRED, UNKNOWN.

## 1. Where the two lines stand (VERIFIED)
- `integration/durable-forget` = 4 commits over `905c77e`: `48bcb94 wip(multi-mac-attention)` (a snapshot of the attention work), `b015cd7`, `f4e7452` (durable device forget), `32ca147` (tests). 69 files changed.
- The owner's tree = `74550de` (= `905c77e` plus one docs commit) plus uncommitted work: an **older state of the attention work** (the snapshot `48bcb94` is newer: for `Attention.kt`, `CallRequestGate.kt`, `AttentionTest.kt`, `CallRequestGateTest.kt` the snapshot has 148/19/187/33 more lines) and the **M2.x work** (QR hardening, test seams, U1, replacePin rollback).
- The 8 untracked `docs/architecture/security/tls13/*.md` in the owner's tree are shorter than the versions committed in `48bcb94`/`32ca147`. The integration tree takes the Durable Forget versions; the older untracked copies in the owner's tree are not needed after the merge.

## 2. What was merged and how
- **25 M2.x files** untouched by Durable Forget were copied as they are (TrustTransactions.kt, QR initiator and tests, `QrPairingCompletion.swift`, `QrPairingResponder.swift`, the test vectors corpus, AGENTS.md, docs/QR_PAIRING_V1.md, ...).
- **5 files touched by both** were 3-way merged (base `48bcb94` for Android, `905c77e` for macOS): Android `DeviceCore.kt`, `PairingCoordinator.kt`; macOS `DeviceCore.swift`, `MacTrustRegistry.swift`, `Pairing.swift`. Six conflict regions, **all in Forget**. All six were resolved to the Durable Forget side, then the M2.x code was adapted to it.
- **Attention work and TLS docs: taken from Durable Forget** (newer than the owner's tree).
- Check that nothing was lost: every file of the owner's tree that differs from the integration tree is either one of the 11 M2.x files that were intentionally changed or one of the 6 older attention/docs files replaced by the newer snapshot (VERIFIED by a file-by-file comparison).

## 3. A semantic conflict, not only a textual one (VERIFIED in the code)
| | M2.x (before) | Durable Forget (kept) |
|---|---|---|
| A Forget whose storage write fails | **rolls back**: the pin is restored and the device stays trusted (B-01 Android, B-02 macOS); the user is told "still paired" | **no rollback**: the revocation is recorded first, the device stays untrusted and is blocked; the removal is retried at the next start; the user is told it will be retried |
| Removed keys | fixed metadata suffix list | every `peer.<id>.*` key, any spelling of the id, re-read after |
| Result type | Boolean | `ForgetOutcome` (macOS) / `DeviceForget.Result` (Android) |
Durable Forget's behaviour is the opposite of the M2.x B-01/B-02 rule by design; it was taken as the decision. **This supersedes M2.3f for Forget** (not for `replacePin`).

## 4. Adaptations of the M2.x code (VERIFIED)
- Android `replacePin` rollback (M2.3f, O-1): it no longer uses the removed `METADATA_SUFFIXES`; it snapshots and restores **every key owned by the device** (`ownedBy`), the same rule as N4's remove. The Durable Forget guard `isRevocationPending` in `replacePin` merged in without conflict on both platforms.
- Android `TrustTransactions`: `forget(deviceId)` replaced by `underLock { ... }`, and the coordinator runs Durable Forget inside the same lock (`trust.underLock { deviceForget.forget(id) }`), so the lock still serialises a QR pin write against Forget.
- macOS `QrPairingCompletion.swift`: `ForgetEffects` and `QrRevocation` removed (dead code: `TrustLifecycle` now owns the revocation and the QR-offer cancel `qrDeviceForgotten`).
- Production QR call sites unchanged: the standing invariant of AGENTS.md holds (no `fresh`/`ephemeralKey`/custom random at `QrPairingInitiator(`/`QrPairingResponder(`: VERIFIED by reading both call sites in the integration tree).

## 5. Tests removed as superseded (each with the reason)
| Removed | Why |
|---|---|
| macOS `QrPairingCompletionTests`: `testForgetRemovesThePinThenResetsAndEndsTheLiveSession`, `testAFailedForgetKeepsThePinAndNeitherResetsNorLogsARevocation`, `testForgetOfADeviceThatIsNotPinnedIsNotAFailure` | tested `QrRevocation` (removed); the failed-forget rollback is the old semantics; Durable Forget has its own coverage (`TrustLifecycleTests`, ...) |
| macOS `MacTrustRegistryTests`: `testAFailedKeychainWriteKeepsThePinAndReportsFailure`, `testForgetCanBeRepeatedAfterAFailure`, `testAFailedRemovalDoesNotTouchOtherPins`, `testTheDeviceRegistryPropagatesTheOutcomeOfForget`, `testRemovingADeviceThatIsNotPinnedIsNotAFailure` | rollback semantics (B-02); the last one assumed that a Forget of an unpinned device passes when storage fails, but N4 records the revocation first, so it now reports "not started" |
| Android `ForgetReliabilityTest`: `aFailedCommitKeepsThePinAndReportsFailure`, `aFailedRemovalDoesNotTouchOtherPins`, `removingADeviceThatIsNotPinnedIsNotAFailure`, `theDeviceRegistryReportsTheOutcomeOfForget` | rollback semantics (B-01); Durable Forget has `DurableForgetTest`, `ForgetFlowTest` |
Two macOS tests were rewritten, not removed (they still test the QR commit against a Forget): the Forget step now calls `registry.forget(id)` and expects `.completed`. Not re-audited here: whether Durable Forget's own tests cover every case the removed ones did (for example the "other pins untouched" property).
**Added:** two integration tests (one per platform) that a QR pin write for a device whose Forget is still pending is refused and pins nothing: Android `TrustTransactionsTest.aQrPinWriteForADeviceWithAPendingForgetIsRefusedAndPinsNothing`, macOS `QrPairingCompletionTests.testAQrPinWriteForADeviceWithAPendingForgetIsRefusedAndPinsNothing`. Both pass.

## 6. Test results in the integration tree (VERIFIED, one run each)
- macOS `swift test` (without `-warnings-as-errors`): **1149 tests, 0 failures** (first run: 1150 tests, 1 failure, the superseded test above, removed). Build succeeded.
- Android `:app:testDebugUnitTest :core:discovery:testDebugUnitTest`: **1091 tests, 0 failures, 0 errors, 0 skipped** (first run: 1084 tests, 4 failures in `ForgetReliabilityTest`, removed as superseded; plus the new test).
- Not run: `-warnings-as-errors` (REL-28 baseline problem is not changed by this merge: UNKNOWN), `./build.sh` builds, any hardware test of the integrated build, lint/assemble of the CI Android job, the Android `replacePin` rollback tests were in the suite and passed.

## 7. Review of the integration (my own review; no agent was started)
1. **QR path vs pending Forget:** both `replacePin` implementations refuse a pin while a revocation is pending (Android `DeviceCore.kt:182`, macOS `MacTrustRegistry.swift:171`), and now each platform has a test. VERIFIED. Residual: the **completion guard** `confirmSession` re-checks only the pin (`evaluate`), not the revocation; N4's `evaluate` returns no key for a pending device (Android `DeviceCore.kt:170`), so it fails closed: INFERRED, not tested on this path.
2. **Failed Forget is not rolled back:** after a failed commit the Android in-memory preferences may already have dropped the keys while the disk still has them (O-1); Durable Forget relies on the recorded revocation to finish after a restart. If recording the revocation fails the result is "not started" and nothing changes. Consistent with its design; its failure paths are covered by `DurableForgetTest` (not re-read in full here).
3. **`replacePin` rollback restores every key of the device**, including other spellings of the id; types restored: String, Int, Long, Boolean, Float, Set<String>. A new type stored later would be dropped on restore silently (INFERRED; the stored types today are String/Int/Long: not verified for every writer).
4. **Behavioural change visible to the user (decision for the owner):** a Forget that cannot finish no longer leaves the device paired and trusted; it leaves it blocked until the retry. That was Durable Forget's goal; M2.3f/M2.3g text and the reports `M2_3E/F/G` still describe the old rule for Forget and are now partly out of date.
5. **Not covered by any automated test in either line (INFERRED from the grep above and the test list):** the `QrPairingResponder` ending its offer on `qrDeviceForgotten` through `TrustLifecycle` after the removal of `QrRevocation`. `TrustLifecycleTests` records the call (`qrForgotten:`), the responder's own test of `deviceForgotten` exists in `QrPairingResponderTests`; the two are not tested together.
6. **Standing invariant (AGENTS.md):** holds in the integration tree (section 4).
7. **No security-reviewer or code-reviewer agent was run.** This merge touches forget, trust and pairing code: per CLAUDE.md a security review is advised; the owner decides.

## 8. State and how to land it
- The integration worktree is at `/private/tmp/claude-501/-Users-tomaszach-projekty-telun-code-bridgey-MAC-android/accc7280-6905-4de6-9dfe-7cccbfb75165/scratchpad/integration` (a scratchpad: may be removed with the session). **The result is saved as a patch** against `32ca147`: `~/projekty/telun/backup/integration-2026-12-08/integration-vs-32ca147.patch` (197 KB, includes new files). The owner's WIP is backed up in `~/projekty/telun/backup/wip-2026-12-08/` (tracked.patch, untracked.tgz, base-commit.txt). An `git add -N` followed by a mixed `git reset` was run **inside the throwaway worktree** only, to export the new files into the patch; no file or commit changed.
- Nothing is committed. Landing needs the owner's decision: for example check out `integration/durable-forget` into a new branch and apply the patch, then review and commit in slices (trust registry and forget adaptations / QR hardening and tests / U1 vector replay / docs).
- The `git worktree` registration exists in the repository's `.git/worktrees`; remove it with `git worktree remove --force <path>` when no longer needed (the owner's decision; not done).

## 9. Review round 1 and what was fixed (2026-12-08)
Both reviews were run by agents on the owner's request (model output, not a human review). **Code-reviewer: MERGE AFTER FIXES. Security-reviewer: SHIP**, three low findings, none blocking.

Fixed (tests and comments only; no production logic changed):
- **Android lock wiring** (code review, medium): new `ForgetLockWiringTest` is a *source scan* (not a behaviour test) that the one production call of `DeviceForget.forget` stays inside `trust.underLock { }` and that `replacePin`/`remember` are called only from `TrustTransactions`/`DeviceCore`.
- **Android rollback coverage** (medium): new `ReplacePinRollbackTest.aFailedReplacementPutsBackKeysOfAnotherSpellingOfTheIdAndOfEveryStoredType` (upper-case spelling of the id, Boolean/Float/Set/Int/Long/String keys).
- **Completion guard vs pending Forget** (low): new `TrustTransactionsTest.theCompletionGuardRefusesAndPinsNothingForADeviceWithAPendingForget` (QR path and legacy path).
- **Ledger failures** (security finding 1): new `ForgetLedgerFailureTest`: a ledger that cannot record the Forget gives `NotStarted` and touches nothing; one that cannot be cleared gives `Pending("ledger")` with the pin removed. The test does **not** assert that the device cannot be paired again in the same process (the simulated storage drops the in-memory entry after a failed commit, which is finding 1B: fail-closed after restart, but availability is lost).
- **Stale comments** in `TrustTransactions.kt`, `ForgetReliabilityTest.kt`, `QrPairingCompletionTests.swift`, `MacTrustRegistryTests.swift`, `docs/QR_PAIRING_V1.md` (`trustLock`).
- Counts in the integration tree afterwards: Android **1098** tests, macOS **1150** tests, 0 failures (one assertion in my first version of the ledger test was wrong and was removed; it is the cause of the second run).

**Not fixed, owner's decision:**
- Security finding 2: on the Mac, `TrustLifecycle` calls `qrDeviceForgotten` *before* `registry.forget` and also when the Forget does not start (`.notStarted`), while on Android the QR repair is cancelled only when the Forget took effect. Effect: availability only. Needs the owner's decision (align with Android or declare intended); it is Durable Forget's code.
- Security finding 3: an unreadable `bridgey.revoked` file on Android looks like an empty ledger (a platform limit; needs a modified app file).
- Residual (code review): disk I/O now happens under the trust lock; macOS `MacTrustRegistry` has no lock of its own and relies on the main actor (not verified that every caller is on main); docs/architecture/security/tls13/migration.md still mentions `METADATA_SUFFIXES` (Durable Forget's document); M2_3E/F/G reports still describe the old rollback rule.

## 10. Review round 2 (2026-12-08)
Second round of the same two agent reviews on the fixes of section 9 (model output, not a human review): **security-reviewer SHIP** (no new finding; findings 2 and 3 stay low; no new test encodes an unsafe expectation); **code-reviewer MERGE** (approves landing in slices; no blocking finding).
Small follow-ups done after round 2 (docs/comments only): the remaining `trustLock` mentions in `docs/QR_PAIRING_V1.md` (3) and `docs/SECURITY_STATUS.md` (1) now say `TrustTransactions.lock`; `ForgetLedgerFailureTest` states its assumption that `RevocationLedger.begin` commits once. Android re-run after these edits: see the count in the owner's summary; the patch was exported again.
Deliberately **not** done: the suggestion to assert `isPending == false` after a failed `begin` (the simulated storage keeps the in-memory entry after a failed commit, finding 1A: it would assert the opposite of what happens); the suggestion to weaken `assertNull(identityKey)` (it is masked by the pending guard, the other assertions carry the proof, noted by both reviewers).
Still open (owner): Mac `qrDeviceForgotten` order for `.notStarted` (both reviewers name it as the single most valuable remaining fix, low impact: availability only); unreadable `bridgey.revoked` on Android (document, perhaps log a warning); disk I/O under the trust lock; `tls13/migration.md` and `remediation.md` still mention `METADATA_SUFFIXES` (Durable Forget's documents); the M2_3E/F/G reports still describe the old Forget rollback rule.

## 11. Mac QR order aligned, docs updated, built and deployed (2026-12-08)
Owner's instructions: do finding 2 by my own judgement; leave finding 3 ("pass"); update the stale documents; **no commit**; build via `./build.sh` and deploy to all platforms; basic tests.

**Finding 2 done (production change, small):** `TrustLifecycle.forget` (macOS) now records the Forget first and calls `qrDeviceForgotten` only when the outcome took effect (`.completed` or `.incomplete`); `.notStarted` changes nothing and leaves the QR offer and the session alone: the same rule as the phone. The function's own comment already said "`.notStarted` changes nothing and keeps the session". A QR write in flight meets the pending revocation (QR pin write is refused while a Forget is pending: tested on both platforms). New tests in `TrustLifecycleTests`: `testAForgetThatDidNotStartLeavesTheQrOfferAndTheSessionAlone`, `testAForgetThatTookEffectEndsTheQrOffer`. **This changes Durable Forget's code and is not covered by a third review round** (the two reviews of section 10 preceded it).
**Finding 3** (unreadable `bridgey.revoked` on Android): not changed, as instructed.
**Docs updated:** `docs/architecture/security/tls13/migration.md` (N4 note on `METADATA_SUFFIXES`), supersession banners on `M2_3C/E/F/G`, `M2_3D`, `M2_4_TEST_COVERAGE_COMPLETION`, `M2_4_FINAL_CLOSURE_AUDIT`; `tls13/remediation.md` line 20 left as it describes the review finding R6 as such.

**Test counts after these edits (integration tree):** macOS 1152, Android 1098, 0 failures (macOS re-run after the QR change; Android unchanged since the previous run).

**Builds (made with `./build.sh` from the integration worktree; branch label "detached", commit `32ca147`, dirty):**
- Android: `~/projekty/telun/builds/android/Telun-Android-detached-debug-2026-12-08-32ca147-dirty.apk`, installed with `adb install -r` on the S23 Ultra (serial `R5CTC1AC2MB`) at 21:02. **Its versionName is the same as the previous build on the phone (`0.6.0-rc.3+g32ca147`)**: the two builds are told apart only by the file name, the install time and the manifest, until a real commit exists.
- macOS: `~/projekty/telun/builds/macos/Telun-macOS-detached-debug-2026-12-08-32ca147-dirty.app`, copied to `/Applications/Telun.app` after quitting the running app. Same identifier `dev.bridgey.mac`, team, hardened runtime and entitlements as the replaced app. **Backup of the replaced app:** `~/projekty/telun/backup/installed-before-integration/Telun.app`.
- `./build.sh macos` has no install step; the install on the Mac was `ditto` into `/Applications` (done by hand, not by the script).
- The second Mac ("MacBook Air - pracovní") is not on this machine and was **not** updated: it still runs its old build.

**Basic checks after the deployment (OBSERVED):**
- Phone: new process, `IDENTITY loaded securityLevel=TRUSTED_ENVIRONMENT created=false` (same key); right after the install `PAIRING verified` with **both** Macs, including the one still on the old build.
- Mac: process running; the identity Keychain item (`p256-secure-enclave-v1`) unchanged (`mdat` 2026-11-08 16:33:26Z); after the replacement the phone logged one clean disconnect and `PAIRING verified` again for this Mac.
- Not done: any manual test of Forget, QR pairing, repair or reset on the integrated build; any screen check of the Mac and phone UI; `-warnings-as-errors`; a build via `build-app.sh` in release mode.
