# M2.3e — Trust Registry: O-1 / B-01 failure consistency analysis

> **Update 2026-12-08 (integration with Durable Forget, N4).** The Forget part of this report (a failed removal is rolled back and the device stays trusted: B-01 on the phone, B-02 on the Mac) is **superseded** on the integrated tree: a failed Forget now records a revocation, keeps the device untrusted and is retried at the next start. The `replacePin` rollback (O-1) is **unchanged in purpose**; it now restores every key of the device instead of a fixed suffix list. See `DURABLE_FORGET_INTEGRATION.md`.

Date: 2026-12-06. Read-only analysis (HEAD `74550de`, branch `feature/multi-mac-attention`). No code, test, build or
commit was made; the working tree is unchanged except this report. Labels: **CONFIRMED** (read in code, or observed
in a test run recorded earlier), **INFERRED** (follows from a platform contract not in the repo), **UNKNOWN**.

## 0. Correction of the premise

The task text says that on a failed `commit()` the **macOS** Trust Registry may stay changed in memory. That is not
what M2.3d reported, and it is not true of the code:

- **O-1 is an Android defect**, in `AndroidTrustRegistry.replacePin` (`DeviceCore.kt:171–195`).
- **macOS has no O-1.** Every macOS mutator restores the in-memory record when `save()` fails (section 3).
  `commit()` does not exist on macOS (Keychain `SecItemUpdate`/`SecItemAdd`).

Everything below is analysed on that basis. One macOS item is related (M-1, `migrateDefaults`), Informational.

## 1. Problem in one paragraph

Android `SharedPreferences.commit()` updates the in-memory map first and then writes the file; if the write fails it
returns `false` but the in-memory values stay changed (INFERRED from the platform contract; the test double
`FlakyPreferences` models it and it was **observed** in M2.3c: the test that asserted "no pin after a failed
commit" failed, because the pin was visible, CONFIRMED on the double). `replacePin` calls `commit()`, calls
`publish()` (which reads that in-memory state and updates the StateFlows) and only then returns `Failed`. It never
restores the old values. `remove` has the restore (the B-01 fix); `replacePin` does not. So after a failed QR pin
write, the process trusts a key that the user was told was not saved.

## 2. History

| Item | What | State |
|---|---|---|
| B-01 (V1 baseline, Medium) | Android Forget used `apply()`: memory changed at once, disk later; a kill could bring the pin back | Fixed (uncommitted): `remove` uses `commit()`, restores on failure, `publish()`, returns the result (`DeviceCore.kt:136–158`), tests in `ForgetReliabilityTest` |
| B-02 (Medium) | Mac `remove` restored the record but returned nothing; Forget claimed success | Fixed (uncommitted): `remove` returns Bool, `forget` reports failure; 6 tests |
| O-1 (found in M2.3c/M2.3d) | Android `replacePin` has the same failure shape as B-01 for the QR pin write; the B-01 fix covered Forget only | Open |

O-1 was not introduced by M2.3c (`replacePin` is untouched by it); it predates it, in HEAD.

## 3. Current implementation, every trust-changing operation

### macOS `MacTrustRegistry` (Keychain, in-memory `devicesByID`, `save()` after each change)

| Operation | On failed `save()` | Verdict |
|---|---|---|
| `replacePin` (QR) | `devicesByID[storedID] = previous` (nil removes a created entry); returns `.failed` | consistent (CONFIRMED) |
| `remember` | `devicesByID[deviceID] = previous`; returns false | consistent |
| `updateMetadata` | restores `previous`; returns false | consistent |
| `remove` | restores `previous`; returns false (B-02) | consistent |
| `migrateDefaults` (init only) | in-memory records stay imported, the `UserDefaults` copies are **not** deleted (`guard changed, save() else { return }`) | M-1, see below |
| `deleteStorageForTesting` | test only | n/a |

`save()` returns false for an encoding error, a failing `persist` or a failing `SecItemUpdate/Add`
(`MacTrustRegistry.swift`, `save()`); callers restore in the same call, so there is no window in which a failed
write is visible to a reader on `.main` (single-threaded use, INFERRED). Memory equals the last successful
persisted state after every operation (CONFIRMED by reading; the Mac tests assert it for pin write and Forget).

**M-1 (Informational).** If the Keychain write fails during the one-time migration, the legacy records stay trusted
in memory for that run only; they are still in `UserDefaults`, so the next launch imports them again. The source
of truth never loses them and no key is invented, so memory ≠ Keychain, but memory = legacy store. Not a trust
widening. Not in scope to change.

### Android `AndroidTrustRegistry` (`SharedPreferences "bridgey.trust"`)

| Operation | Write | Failure behaviour | Verdict |
|---|---|---|---|
| `replacePin` | `commit()` | result `Failed`; **memory keeps the new pin**; `publish()` runs on the changed state | **O-1** |
| `remove` | `commit()` | restores previous values with a second `commit()`, `publish()`, returns false | consistent (B-01 fix) |
| `save` (used by `DeviceRegistry.remember`) | `apply()`, no result | memory changes at once, disk later, a failure is silent | divergence possible, direction see below |
| `updateMetadata` | `apply()`, guarded by an existing pin | same as `save` | metadata only |

Reference: `remember` is called from `TrustTransactions.confirmSession` only when `writesPin()` (non-QR session);
`updateMetadata` from `DeviceRegistry.recordConnection` (`PairingCoordinator.kt:4423`).

## 4. Memory versus persistent state

| Case | Memory | Disk | Direction |
|---|---|---|---|
| `replacePin` Created, commit fails | pin **present** | no pin | memory trusts more than disk: trust the user was told was refused |
| `replacePin` Replaced, commit fails | new key, old metadata removed | old key and old metadata (INFERRED: the file is written atomically with a backup) | memory has the **new** key, restart returns the **old** key |
| `replacePin` Refreshed, commit fails | new `lastSeen` | old `lastSeen` | harmless |
| `remove`, commit fails | restored (old pin) | old pin | consistent |
| `save`/`updateMetadata` via `apply()`, write fails later | new | old | fail-safe on a restart for a new pin (unpinned); an updated name/lastSeen is lost; not reported (UNKNOWN how often) |

Effect of the O-1 case, **CONFIRMED by the code path** and **OBSERVED on the double**: `TrustTransactions.commitQrPin`
returns false; `PairingCoordinator.runQrHandshake` then calls `qrFail(SAVE_FAILED)` and does not send M6. The Mac
that scanned side finishes without an M6 (it times out). The phone's UI shows a failure while
`registry.identityKey(mac)`, `trustedDeviceIds` and `trustedDevices` (the flows read by the device list and by
`registry.evaluate`) already contain the Mac. Consequences, INFERRED, not demonstrated on a device:
- the device list shows the Mac as paired; a later TCP reconnect from that Mac finishes as a paired reconnect
  (`evaluate == TRUSTED`) although the user had no success message and the other side saw M6 missing;
- for a **Replaced** write the new key is trusted and the old one is not, in memory; after a restart the opposite
  holds (old key trusted). Neither state is what the user saw;
- `resetDeviceState` of a replacement (the effect that clears per-device state) did **not** run, because the
  coordinator saw `Failed`, so the new key lives with the old key's per-device state (grants, drafts).

Likelihood of a failed commit: rare (storage full, I/O error); UNKNOWN on the S23.

## 5. Can the original values be restored without side effects? (question 6)

Yes, with a pattern already used in `remove`:
- Before the editor is built, capture the current values of `peer.<id>.<suffix>` for the `METADATA_SUFFIXES` of the
  stored id (typed: String, Int, Long; there are no other types), from `preferences.all`.
- On a failed commit, a second editor: remove all suffixes of the id, put back the captured values (removals are
  applied before puts inside one commit, the comment in the code says so), `commit()`, then `publish()`.
- For `Created` the captured set is empty, so the restore is just the removal of the new keys.
- Side effects: a second write to disk; if it also fails, the disk is unchanged from before (the first write failed)
  and memory is restored by the editor regardless of the disk result (the same property that causes O-1, here
  used in the right direction). Observers of the StateFlows (`trustedDeviceIds`, `trustedDevices`) see the pin
  appear and disappear between `commit()` and `publish()` only if `publish()` is called twice; the plan below calls
  `publish()` once, after the restore (CONFIRMED that `remove` does the same).
- A reader that does not take the registry monitor (`identityKey`, `record`, `evaluate`) can see the unconfirmed
  pin between the first `commit()` and the restore: a few microseconds under `@Synchronized` writers, but readers
  are unsynchronised (CONFIRMED, they have no `@Synchronized`). The `TrustTransactions` lock covers the guard and
  Forget, not other readers (INFERRED to be benign; UNKNOWN whether any reader acts on that instant).

## 6. Question 8: is the same problem on Android elsewhere?

- `replacePin`: yes (O-1). 
- `remove`: no, fixed.
- `save`/`updateMetadata`: a different kind (async `apply()`), not a failed `commit()`: a silent loss, not a false
  acceptance for a new pin. Out of scope; record as a separate observation (A-1) and decide separately.
- `AndroidIdentity`/Keystore and the `identityPrefs.edit().putBoolean(...).commit()` calls: not examined here.

## 7. Minimal fix proposal (not applied)

Android only, `AndroidTrustRegistry.replacePin` only; no change to macOS, `remove`, `TrustTransactions` or the
coordinator.

1. Capture `previous` = typed values for `peer.$id.<suffix>` (id = stored id or the new id) from
   `preferences.all` before `preferences.edit()`.
2. After `.commit()`: if `!stored`, run the restore from section 5 (one editor, remove all suffixes of the id, then
   put `previous`, `commit()`).
3. `publish()` once, after the restore; return `Failed` as now.

Everything before the write (compare-and-set, `existing == null && name.isBlank()` check, naming rules) and the
success path stay byte-identical. Estimated size: about 15 lines in one method; a small private helper for the
restore may be shared with `remove` later, but **do not refactor `remove` in this change** (it is tested and
correct).

## 8. Negative tests proposed (JVM, `FlakyPreferences`, no coordinator)

In `ForgetReliabilityTest`'s sibling (new class, or an addition to `TrustTransactionsTest` for the first two):
1. Created, commit fails: `replacePin` is `Failed`; `identityKey` null; no key of the id left in the preferences;
   `trustedDeviceIds` and `trustedDevices` do not contain it; the failure is repeatable and a later write with a
   working commit succeeds as `Created`.
2. Replaced, commit fails: the old key, the old name, platform, device type, protocol version and lastSeen are back;
   the flows show the old record; no metadata was lost (the removal in the same editor is undone).
3. Refreshed, commit fails: lastSeen and name unchanged.
4. The restore commit also fails (`failCommits` stays true): memory still shows the old record (the double applies
   in memory); no exception.
5. Compare-and-set after a failure: with the old key still pinned, a second `replacePin(expected = old)` with a
   working commit gives `Replaced`; with `expected = new` gives `Failed` (the new key was never pinned).
6. Other pins untouched (a second device's keys and flows identical before and after).
7. `commitQrPin` level: after a failed write `effects.calls == ["recorded:Failed"]` and, restoring the assertion
   removed in M2.3c, `identityKey == null` and `confirmSession(...)` is false.
8. Optional ordering test with the `onCommit` hook: the first `commit()` sees the new values, the second restores,
   and `publish()` (flow update) happens after the second.

macOS: no new negative tests required for O-1; the existing failed-write tests cover `replacePin`, `remove`,
`remember`, `updateMetadata` rollback. An optional test for M-1 would need an injected `persist` and a seeded
`UserDefaults` suite (one test: failed migration save leaves the defaults untouched).

## 9. Risks of the proposed fix

| Risk | Assessment |
|---|---|
| Wrong typed restore (Int/Long confusion) | Low; the same cast `remove` uses; covered by test 2 |
| Second commit fails and the disk is unknown | Disk holds the previous state (INFERRED: failed atomic file write); memory restored regardless; test 4 |
| A reader sees the unconfirmed pin for a moment | Present today for much longer (until restart); the fix shortens it; not eliminable with `SharedPreferences` |
| Behaviour change on the success path | None by construction; tests 1–3 and the 14 + 6 existing tests guard it |
| Hidden dependency on the pin staying after `Failed` | None found: the coordinator treats `Failed` as `SAVE_FAILED`, no caller reads the pin afterwards (CONFIRMED by `rg` of `replacePin` users: `TrustTransactions` only) |
| Interaction with `apply()` paths (A-1) | `remember`/`updateMetadata` use `apply()`; a restore commit may flush pending applies of other keys; no semantic problem (INFERRED) |

## 10. Recommendation

**The fix is needed**, severity Low to Medium (rare trigger, but the failure direction is the wrong one: the process
trusts a key the user was told was not saved, and a replacement has the old/new key split-brain between memory and
disk). It is small, local and has a proven pattern in the same class.

How to implement safely: (1) write the negative tests of section 8 first (1, 2, 4 and 7 will fail on the present
code, which proves O-1 on the double); (2) apply the three-step change in section 7 to `AndroidTrustRegistry.replacePin`
only; (3) run the focused set again (`ForgetReliabilityTest`, `TrustTransactionsTest`, the QR classes; baseline 86
tests); (4) review the diff for "success path unchanged" and ask for `security-reviewer` before it is committed, as
the change touches trust; (5) do not touch macOS, `remove` or the coordinator. Do **not** fold in A-1 (`apply()`
paths) or M-1; decide those separately.

Open items: UNKNOWN real frequency of a failed commit on the S23; UNKNOWN whether the file write after a failed
commit leaves the old file (INFERRED); no hardware test.

## 11. State of the tree

HEAD `74550de`, branch `feature/multi-mac-attention`; nothing committed, stashed or reset; no code or test touched.
This report is the only new file (in the untracked `docs/qr-pairing-v2/` folder).
