# M2.3g — Independent security review of the Android `replacePin` rollback (M2.3f)

> **Update 2026-12-08 (integration with Durable Forget, N4).** The Forget part of this report (a failed removal is rolled back and the device stays trusted: B-01 on the phone, B-02 on the Mac) is **superseded** on the integrated tree: a failed Forget now records a revocation, keeps the device untrusted and is retried at the next start. The `replacePin` rollback (O-1) is **unchanged in purpose**; it now restores every key of the device instead of a fixed suffix list. See `DURABLE_FORGET_INTEGRATION.md`.

Date: 2026-12-06. Static, read-only review of the working tree against HEAD `74550de` (branch
`feature/multi-mac-attention`). No code, test, build, commit or stash was made; this report is the only new file.
No review agent was launched (none requested); the review is by the main session, so it is **not independent of the
author** of M2.3f in the strict sense. Static review is not hardware verification.
Labels: **CONFIRMED** (read in the repo), **SOURCE** (supported by Android documentation or AOSP source as found by
web search, read as search summaries, not fetched line by line), **INFERRED**, **UNKNOWN**.

Sources used for platform semantics:
[SharedPreferences reference](https://developer.android.com/reference/android/content/SharedPreferences),
[Save simple data with SharedPreferences](https://developer.android.com/training/data-storage/shared-preferences),
[AOSP `SharedPreferencesImpl.java`](https://github.com/aosp-mirror/platform_frameworks_base/blob/master/core/java/android/app/SharedPreferencesImpl.java),
[Expo issue 48988 (discarded `commit()` result)](https://github.com/expo/expo/issues/48988).

## 1. Verdict

**APPROVED WITH CONDITIONS.** No Critical, High or Medium finding. The fix does what it says, is minimal, keeps the
synchronisation and compare-and-set unchanged, and is correct under both plausible platform semantics (section 3).
The conditions are recording facts the owner must accept as UNKNOWN or follow up on, not code changes required before
continuing (section 8).

## 2. Findings

| # | Severity | Status | Title |
|---|---|---|---|
| G-1 | Low | CONFIRMED | Unsynchronised readers can see the unconfirmed pin between the failed commit and the rollback |
| G-2 | Low | CONFIRMED (latent) | The typed restore silently drops a value of a type it does not know (`when` without `else`) |
| G-3 | Informational | SOURCE / INFERRED | The code comment and the shared test double say "removals before puts"; the platform applies the last call per key. The fix is safe only because it calls remove first, put second |
| G-4 | Informational | CONFIRMED | Test double matches the platform's *failure* behaviour by assumption; it cannot prove it |
| G-5 | Informational | CONFIRMED | Two new tests do not discriminate (they pass on the old code) |
| G-6 | Informational | INFERRED | Double fault (write reports false but reached disk, and the rollback commit also fails) leaves memory old and disk new |

### G-1 — transient visibility to unsynchronised readers (Low)
Evidence: `replacePin` is `@Synchronized` (`DeviceCore.kt:170`), but `identityKey`, `record`, `evaluate` and the
`trustedDeviceIds` flow readers take no lock; the values are visible in memory from the first `commit()` until the
restore (two disk writes on a failing path). Readers outside the registry monitor and outside the `TrustTransactions`
lock exist: `PairingCoordinator.kt:3342, 3375, 3385, 3416 (registry.evaluate in the confirm handler), 3011, 3441,
2916, 4289`. The flows (`trustedDeviceIds`, `trustedDevices`) are **not** affected: `publish()` runs after the
rollback (CONFIRMED order).
Impact: a decision made in that window may see "paired" for a key that is then rolled back (for example the
`paired=` hints sent to a peer, or `ConfirmGate.decide` returning a trusted outcome). It cannot make a session
connected: `completeIfConfirmed` ends in `trust.confirmSession`, which holds the same `TrustTransactions` lock that
`commitQrPin` holds around `replacePin` including the rollback, so the guard sees only the rolled-back state
(CONFIRMED by reading `TrustTransactions.commitQrPin` and `confirmSession`). Before the fix the same readers saw the
unconfirmed pin until restart, so this is a strict improvement.
Recommendation: accept; no code change. (A fix would need a registry-level read lock, which is out of scope.)

### G-2 — unknown value types are dropped on restore (Low, latent)
Evidence: the restore `when (value)` handles `String`, `Int`, `Long`; no `else` (`DeviceCore.kt`, `replacePin`
rollback; the same shape exists in `remove`). The keys it restores are `METADATA_SUFFIXES` = name, identityKey,
platform, deviceType (String), protocolVersion (Int), lastSeen (Long) (CONFIRMED against the writers in
`save`, `updateMetadata`, `replacePin`). Today nothing else is stored under those keys.
Impact: none today; if a suffix of another type (Boolean, Float, Set) is added to the list, a failed write would
delete that value instead of restoring it.
Recommendation: later, an `else` branch that logs or throws, or a test that fails when `METADATA_SUFFIXES` gets a
type the restore does not know. Not blocking.

### G-3 — "removals before puts" is not a platform guarantee (Informational)
Evidence: the comment in `replacePin` (`// SharedPreferences applies removals before puts in one commit`) and the
shared double `InMemoryPreferences` (it applies `removals`, then `changes`, whatever the call order,
`MultiDeviceCoreTest.kt` ~560–575). AOSP's `EditorImpl` keeps one `mModified` map per key, where `remove(key)` stores
a sentinel and a `put` stores the value, so the **last call for a key wins**; `clear()` is applied first (SOURCE,
search summary of `SharedPreferencesImpl`; the exact lines were not read: INFERRED).
Impact: the code order in both the original write (removals, then three puts) and the rollback (removals, then
puts of the previous values) is remove-first, put-second, so it is correct under the platform rule too. A later
edit that puts before removing would work in the tests and fail on a device.
Recommendation: correct the comment when the file is next touched; optionally add a test double mode with
last-call-wins. Not blocking.

### G-4 — the double encodes the assumption it is meant to test (Informational)
`FlakyPreferences` applies the change to memory and then returns `!failCommits`. That is the assumption (memory
first, disk result second). The tests therefore show that the code is correct **if** the platform behaves like
the double. They cannot show that it does. Real-platform behaviour: SOURCE says `commit()` calls `commitToMemory()`
then `enqueueDiskWrite(...)`, waits for it and returns the disk result; the reference states that the return is
whether the values were written to persistent storage. That a failed disk write does not undo the memory change is
INFERRED from that structure (no code path that reverts the map was found in the summaries) and consistent with the
Expo report of a discarded false `commit()` result; **UNKNOWN on a device**. See section 6 on why this matters
less than it seems.

### G-5 — non-discriminating tests (Informational)
`otherDevicesAndTheirPinsAreUntouchedByAFailedWrite` and `theSuccessfulPathIsUnchanged` passed on the old code too
(M2.3f section 5). They are regression guards, not O-1 proofs; the other ten new tests fail on the old code.

### G-6 — double fault (Informational)
The official reference warns that `commit()` returns only a boolean (documented as true when written to
persistent storage; the summary of the reference also notes it can report false in cases that are not a clean
failure: SOURCE, not read in full). If the first commit returned false although the data reached disk, and the
rollback commit also failed to reach disk, the process would show the old state in memory while a restart would show
the new pin. Requires two I/O faults at once; the same class exists in `remove` (B-01). Not a regression.

## 3. Rollback correctness (section 1 of the task)

- **Snapshot complete?** Yes for what `replacePin` writes: it writes name, identityKey, lastSeen and, on
  `Replaced`, removes all six suffixes; the snapshot covers all six (`METADATA_SUFFIXES`) for the same `id` the
  write uses (CONFIRMED). Keys outside the list are never touched by `replacePin`.
- **Taken from a safe place?** `preferences.all` is read once into `all`, and the needed values are copied into
  `previous` before the editor is created; it does not matter whether the platform returns a live map or a copy
  (AOSP returns a copy: SOURCE/INFERRED), because the values are copied immediately.
- **Types:** String, Int, Long are restored; nothing else is stored under those keys (G-2).
- **Order:** capture → compare-and-set decision (before, unchanged) → write → restore if `!stored` → `publish()` →
  return. `publish()` therefore never publishes the unconfirmed state (CONFIRMED). A restore for `Created`
  (`previous` empty) removes the new keys; for `Replaced`, it removes all suffixes and puts the old values back.
- **First commit fails:** the memory holds the new values (assumption, G-4); the disk holds the old state (SOURCE:
  AOSP writes through a temporary file with a backup; INFERRED). The restore runs.
- **Second commit fails:** memory is restored by the same memory-first mechanism, disk is unchanged from before the
  first write (the first write also failed). Result: memory = disk = old state. The result of the second commit is
  not checked (as in `remove`).
- **Robust to the semantics:** if, contrary to the assumption, the platform reverted the memory on a failed disk
  write, the rollback would write the old values over the old values, a harmless no-op and still correct. The fix is
  therefore correct under both semantics; the only remaining unsafe combination is G-6.

## 4. SharedPreferences contract (section 2 of the task)

| Statement | Basis |
|---|---|
| `commit()` returns whether the values reached persistent storage; it gives no reason | SOURCE: reference |
| `commit()` and `apply()` change the in-memory object immediately | SOURCE: training guide for `apply()`; AOSP `commitToMemory()` before `enqueueDiskWrite` for `commit()` |
| A failed disk write does not revert the in-memory change | INFERRED; not stated in the reference; UNKNOWN on a device |
| `getAll()` returns a copy | INFERRED (AOSP); irrelevant here because values are copied at once |
| remove vs put in one editor: last call per key wins | SOURCE (search summary of AOSP); not read line by line |
The fix relies on guaranteed behaviour for the success path and on an assumption only for the failure path, and (3)
shows that the assumption is not needed for correctness.

## 5. Concurrency and Trust Registry (section 3)

- **Synchronisation preserved:** `@Synchronized` on `replacePin` unchanged; the restore runs inside the same
  monitor. `save`, `updateMetadata` and `remove` are also `@Synchronized` on the same object (CONFIRMED), and the
  only code that holds the trust preferences object is `AndroidTrustRegistry` (`getSharedPreferences("bridgey.trust")`
  appears once, `PairingCoordinator.kt:584`). So no writer can change state between the snapshot and the restore.
- **No overwrite of a newer state:** the restore restores only keys of this `id`, from a snapshot taken in the same
  monitor hold; nothing else can have changed them (CONFIRMED). `apply()` writes queued earlier by the same monitor
  are already in memory and are part of the snapshot.
- **Compare-and-set preserved:** the checks `current != expectedKey || (existing == null && name.isBlank())` run
  before the snapshot and are unchanged (diff). After a failed write the state equals the state before the call, so
  a second attempt sees the same expectation (tests).
- **Lock order:** `TrustTransactions.lock` → registry monitor; the restore adds no new lock.

## 6. Test coverage (section 4)

- `ReplacePinRollbackTest` matches the **modelled** platform behaviour (G-4), including a full-preferences snapshot
  comparison for Replaced and Refreshed, the second-commit failure, a commit hook that fails only the first
  commit, other pins, compare-and-set before and after, and the `commitQrPin` level. Ten of 12 fail on the old code
  (G-5 for the other two).
- Not covered: `commit()` throwing; a concurrent reader during the window (G-1); an unknown value type (G-2); a
  last-call-wins double (G-3); the real platform.
- Must be verified on a device or against real `SharedPreferencesImpl`: that a failed commit leaves memory changed
  and that the rollback restores memory when its own commit fails. Inducing a failed commit on a phone is hard
  (full storage, a read-only directory); a Robolectric or instrumented test is not available in this project
  (no `androidTest`). Because of section 3 this check improves confidence in the *diagnosis* of O-1 more than the
  correctness of the fix.

## 7. Scope check

`git diff` of the production file is the 18-line hunk reported in M2.3f; `save`, `updateMetadata`, `remove` and
macOS are unchanged (CONFIRMED by the diff against the saved pre-task copy and `git status`). Test-support changes:
`FlakyPreferences` reads the result before the hook (no effect on existing tests), `TrustTransactionsTest` re-adds
two assertions. No test helper is reachable from production.

## 8. Conditions and recommendations

Conditions for approval (none changes code):
1. The owner accepts as **UNKNOWN until observed**: the real-platform memory behaviour after a failed commit (the
   fix is correct either way) and the real frequency of a failed commit on the S23.
2. G-1 is accepted as a known transient; the guard path is protected by the lock.
3. Before the work is committed, security-reviewer / human review of the QR trust path as a whole remains
   outstanding (unchanged from earlier).

Recommended follow-ups (separate, low priority): G-2 (`else` branch or guard test), G-3 (fix the comment, optional
last-call-wins test double), F-1/R-1 and A-1 (still open, outside this change).

## 9. Decision

**APPROVED WITH CONDITIONS** (section 8). Nothing must be fixed before continuing. State: HEAD `74550de`, branch
`feature/multi-mac-attention`, nothing committed; the existing uncommitted work is preserved.
