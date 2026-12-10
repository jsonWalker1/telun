# M2.3f — Android Trust Registry: `replacePin` rollback (O-1)

> **Update 2026-12-08 (integration with Durable Forget, N4).** The Forget part of this report (a failed removal is rolled back and the device stays trusted: B-01 on the phone, B-02 on the Mac) is **superseded** on the integrated tree: a failed Forget now records a revocation, keeps the device untrusted and is retried at the next start. The `replacePin` rollback (O-1) is **unchanged in purpose**; it now restores every key of the device instead of a fixed suffix list. See `DURABLE_FORGET_INTEGRATION.md`.

Date: 2026-12-06. Basis: `M2_3E_TRUST_REGISTRY_FAILURE_ANALYSIS.md`. Branch `feature/multi-mac-attention`, HEAD
`74550de` (unchanged); nothing committed. Work stopped here for an independent security review.

## 1. Result

O-1 is fixed in `AndroidTrustRegistry.replacePin`: after a failed `commit()` the previous values are restored
before `publish()`, so an unconfirmed pin is never trusted or published. 12 new tests, written first, failed on the
old code (11 of 26 in the run) and pass with the fix. The focused Android set is **98/98, 0 failures, 0 skipped**
(baseline 86 + 12). macOS untouched. Only the focused set was run, not the full suite.

## 2. Changed files

| File | Change |
|---|---|
| `android/app/src/main/java/dev/bridgey/android/DeviceCore.kt` | production: `AndroidTrustRegistry.replacePin` only (+18 lines) |
| `android/app/src/test/java/dev/bridgey/android/ReplacePinRollbackTest.kt` | new, 12 tests |
| `android/app/src/test/java/dev/bridgey/android/FlakyPreferences.kt` | test support: the commit result is read before `onCommit` runs, so a hook can change the result of the next commit only (existing tests unaffected) |
| `android/app/src/test/java/dev/bridgey/android/TrustTransactionsTest.kt` | the assertions removed in M2.3c are back: after a failed write no pin and the guard refuses |

`git status --short`: 50 entries before, 51 after; the only new entry is `ReplacePinRollbackTest.kt`. The other
three files were already modified or untracked. No other file changed.

## 3. Implementation

Diff of the production file against its state before this task (the whole change):

```diff
@@ replacePin
+        // What is stored before the write, to put back when commit() fails (O-1; same as remove).
+        val all = preferences.all
+        val previous = METADATA_SUFFIXES.mapNotNull { suffix -> all["peer.$id.$suffix"]?.let { suffix to it } }
         val editor = preferences.edit()
         ... (unchanged: removals, three puts, .commit())
+        if (!stored) {
+            // A failed commit() has already changed the in-memory values: restore them before anything is
+            // published, so a pin the user was told was not saved is never trusted.
+            preferences.edit().apply {
+                METADATA_SUFFIXES.forEach { remove("peer.$id.$it") }
+                previous.forEach { (suffix, value) -> ... putString / putInt / putLong ... }
+            }.commit()
+        }
         publish()
         return if (stored) result else PinWriteResult.Failed
```

Unchanged: the `@Synchronized`, the compare-and-set and blank-name checks before the write, the order (capture →
write → [restore] → `publish()` → result), the return values, and the success path (the `if` is skipped). The
restore is the pattern of `remove` (B-01): one editor, removals applied before puts. For a created pin `previous` is
empty, so the restore only removes the new keys; for a replacement it also removes the keys the failed write
dropped and puts the old values back. `publish()` runs once, after the restore, so the flows never show the
unconfirmed state. `save`, `updateMetadata`, `remove` and every other method are untouched.

## 4. Failure behaviour of the rollback

- The write fails, the rollback commit succeeds: memory and disk both hold the old state.
- The write fails and the rollback commit also reports failure (test with `failCommits` kept true): the double
  applies edits in memory before reporting, as the real `SharedPreferences` does (INFERRED for the real platform),
  so memory is back to the old state; the disk was never changed by the failed write (INFERRED: atomic file write).
  The result of the rollback commit is not checked, as in `remove`. If the platform did **not** apply the rollback
  in memory when its own commit fails, memory would keep the unconfirmed values: UNKNOWN on a device, not testable
  here.
- No exception path was added.

## 5. Tests

`ReplacePinRollbackTest` (12): failed Created leaves no key, record, flow entry or device; failed Replaced keeps the
old key and every old metadata value (name, platform, device type, protocol version, lastSeen), checked as a full
snapshot of the preferences; failed Refreshed keeps lastSeen and name; rollback commit failing too, for a
replacement and for a create (old state published); only the first commit failing (exactly two commits happen);
other pinned devices untouched, by a failed replacement and by a failed create; compare-and-set after a failure
(old key still expected; the new key was never pinned; a create after a failed create works); the successful
paths (Created, Refreshed, Replaced) unchanged; `commitQrPin` over a failing registry (effects only
`recorded:Failed`, no pin, `evaluate` UNKNOWN, `confirmSession` false). Plus the restored assertions in
`TrustTransactionsTest.aFailedPinWriteReportsFailure...`.

| Run | Result |
|---|---|
| Before the fix (new tests + `TrustTransactionsTest`) | 26 tests, **11 failed** (all O-1 cases; the success-path and "other device, failed replacement" tests passed, as expected) |
| After the fix, focused set | `ReplacePinRollbackTest` 12, `TrustTransactionsTest` 14, `ForgetReliabilityTest` 6, `QrPairingInitiatorTest` 21, `QrPairingPhase2Test` 18, `QrPairingV1Test` 15, `IdentityTrustTest` 12 = **98**, 0 failures, 0 skipped |

Logs in the session scratchpad: `m23f-before-fix.log`, `m23f-after-fix.log`.

## 6. Limits and unresolved

- The reviewer should check that nothing else reads the preferences during the window between the failed commit and
  the rollback (readers are unsynchronised; the window is unchanged in kind and now short).
- A-1 (`save` and `updateMetadata` use `apply()` without a result) and macOS M-1 are **not** addressed, by decision.
- Behaviour on a device (S23) and the real frequency of a failed commit: UNKNOWN; no hardware test.
- Full Android and macOS suites were not run.
- The M2.3d wording "O-1 not fixed" is now outdated for `replacePin`; R-3 of that report is addressed by this change.

## 7. Working tree

HEAD `74550de`, branch `feature/multi-mac-attention`; no commit, stash, reset or branch change. Existing work in
progress preserved. A copy of `DeviceCore.kt` from before this task is in the scratchpad
(`DeviceCore.kt.before-m23f`) and was used for the diff. Ready for independent security review.
