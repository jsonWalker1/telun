# M2.3c — Coordinator test seams, phase 1: implementation report

> **Update 2026-12-08.** `QrRevocation`, `ForgetEffects` and `TrustTransactions.forget` described here were removed in the integration with Durable Forget (Forget is now run by `TrustLifecycle` on the Mac and by `DeviceForget` inside `TrustTransactions.underLock` on the phone). See `DURABLE_FORGET_INTEGRATION.md`.

Date: 2026-12-06. Branch `feature/multi-mac-attention`, HEAD `74550de` (unchanged; nothing committed).
Basis: `M2_3A_COORDINATOR_TEST_SEAM_ANALYSIS.md`, `M2_3B_COORDINATOR_TEST_SEAM_DESIGN.md`. Owner approval: Android
`TrustTransactions` (`commitQrPin`, `forget`, `confirmSession`) and macOS `QrCompletion`, `QrRevocation`,
`QrSessionRules`. `QrPhoneFinish` was **not** implemented. Evidence labels: VERIFIED (run or read in this task),
INFERRED, UNKNOWN.

## 1. Summary

- Existing production logic was moved, in the same order, into small `internal` units. Locks stayed; the Android
  lock moved with the code and has one owner. No trust check was weakened or moved.
- 25 tests were added (Android 14, macOS 11) that call the real production logic without a coordinator, a
  listener or the production Keychain item.
- Android focused set: 86 tests, 0 failures, 0 skipped (baseline 72 + 14). macOS focused set: 121 tests,
  0 failures (baseline 110 + 11). Only the focused QR/trust sets were run, not the full suites (VERIFIED).
- No change to synchronisation or security logic beyond the approved move was needed, so no stop was required.
- Separate finding recorded, not fixed: the window after the Android completion guard (section 7).
- One observation about `SharedPreferences` after a failed commit (section 8, O-1).

## 2. Changed files (exact)

Production, new:
- `android/app/src/main/java/dev/bridgey/android/TrustTransactions.kt` (`TrustTransactions`, `QrPinEffects`)
- `macos/Sources/BridgeyMac/QrPairingCompletion.swift` (`QrTrustEffects`, `QrCompletion`, `ForgetEffects`,
  `QrRevocation`, `QrSessionRules.acceptsMessage`)

Production, edited (these files already carried other uncommitted work; only the parts below were touched):
- `android/app/src/main/java/dev/bridgey/android/PairingCoordinator.kt`: `trustLock` deleted; one
  `private val trust = TrustTransactions(registry)` after `registry`; `forget`, `completeIfConfirmed` and
  `writeQrPin` call it.
- `macos/Sources/BridgeyMac/Pairing.swift`: `forget(deviceID:)`, `completeQrPairing`, first guard of `receiveQr`.

Tests, new: `android/.../FlakyPreferences.kt`, `android/.../TrustTransactionsTest.kt`,
`macos/Tests/BridgeyMacTests/QrTestPhone.swift`, `macos/Tests/BridgeyMacTests/QrPairingCompletionTests.swift`.
Tests, edited: `ForgetReliabilityTest.kt` (its private `FlakyPreferences` moved to the shared file; 6 tests
unchanged), `QrPairingResponderTests.swift` (the `Phone` helper moved to `QrTestPhone.swift`; `private typealias
Phone = QrTestPhone`; 35 tests unchanged).

Report: this file. No other file was touched (section 10).

## 3. The seams

### Android `TrustTransactions(registry)`
No default constructor parameters; the lock is a private field.
- `commitQrPin(write, nowMillis, effects)`: `replacePin` under the lock; then `effects.recorded(result)`;
  `Failed` returns false; otherwise `effects.endSessionsOf(id)`; on `Replaced` `effects.resetDeviceState(id)`;
  true. The effects run outside the lock, as before. Effect bodies (diagnostics line; the two `endSession`
  statements; `resetDeviceState`) are the previous lines, in the coordinator.
- `forget(deviceId)`: `synchronized(lock) { registry.forget(deviceId) }`.
- `confirmSession(ownsDeviceId, mustBePinned, writesPin, deviceId, identityKey, name)`: one `synchronized(lock)`
  evaluating `ownsDeviceId() && (!mustBePinned() || evaluate == TRUSTED) && (!writesPin() || remember(...))`.
  The three lambdas only read state (`peers.deviceId(current) == id`, `current.confirmedAsPaired ||
  current.qrPaired`, `!current.qrPaired`), inside the lock, with no network and no mutation.

### macOS (no `import Network`, no coordinator reference)
- `QrCompletion.commitPin(write, registry, responder, effects)`: `registry.replacePin`; `responder.pinWritten`
  (false → nil); `.failed` → nil; then effects `pinWritten`, `endOtherSessions(id)`, `.replaced ? resetDeviceState
  : cancelReconnect`, `trustChanged`. Returns `(id, result)` (the result is still needed for the `paired`
  diagnostics line). The failure branch (`save_failed`, `performQr(.close(.failed))`) and everything from
  `current.qrMode = false` stay in the coordinator.
- `QrRevocation.forget(deviceID, registry, effects)`: name read; `registry.forget`; on failure `logFailed`,
  `trustChanged`, `endLiveSession`, `reportFailure(name)`, false; on success `trustChanged`, `resetDeviceState`,
  `endLiveSession`, `logRevoked`, true. `qrResponder.deviceForgotten` stays in the coordinator, before it.
- `QrSessionRules.acceptsMessage(closing:registered:)`: `!closing && registered`, used as the first guard of `receiveQr`.

## 4. Comparison with the original order of operations (VERIFIED by reading the diff)

| Place | Before | After | Same order |
|---|---|---|---|
| Android `forget` | `synchronized(trustLock) { registry.forget }` | `trust.forget` (same body, same lock) | yes |
| Android `completeIfConfirmed` | `synchronized(trustLock) { peers.deviceId==id && (!(confirmedAsPaired||qrPaired) \|\| evaluate==TRUSTED) && (qrPaired \|\| remember) }` | `trust.confirmSession(...)`; `writesPin = !qrPaired` (`qrPaired \|\| remember` ≡ `!writesPin \|\| remember`) | yes; short-circuit order kept |
| Android `writeQrPin` | replacePin under lock → diagnostics → Failed returns false → end session + end pending dials → reset if Replaced → true | same, as `commitQrPin` + `QrPinEffects` | yes |
| macOS `completeQrPairing` | replacePin → `pinWritten` → (fail branch) → `qrLockedSession=nil` → end pending → end connected → reset or cancelReconnect → `trustedDeviceIDs` → `peersChanged` → state install | same effects in the same order; state install unchanged | yes |
| macOS `forget` | NSLog(failed) → trustedDeviceIDs → end session → failureMessage → refreshState; success: trustedDeviceIDs → reset → end session → NSLog(revoked) | same, `logFailed` kept first | yes |
| macOS `receiveQr` guard | `!current.qrClosing, peers.contains(current)` | `acceptsMessage(closing:registered:)` | yes |

Differences by construction (not behaviour): the Android lock object is now created in `TrustTransactions` (one
instance, three users; `rg trustLock` finds only a comment); closures capture `self` with `[unowned self]`
(synchronous use only). Synchronisation: unchanged on both platforms.

## 5. New tests and results

Android `TrustTransactionsTest` (14, JVM, no `androidTest`): successful pairing (effects order); failed write
(only `recorded(Failed)`); Forget during finishing then guard refuses; Forget before a refresh commit; guard
refuses a session that no longer owns its device id and writes nothing; guard refuses a key other than the pin;
guard writes a pin for an unpinned reconnect and refuses an identity mismatch; reconnect after Forget cannot pin
again; repeated commit fails with no effect; replacement order (`recorded`, `end`, `reset`); effects run after the
lock is released; Forget waits for a guard holding the lock (deterministic latches, bounded waits); Forget waits
for a commit blocked inside `commit()` (storage hook); stress, 200 iterations, refresh commit against Forget.

macOS `QrPairingCompletionTests` (11, XCTest): successful pairing (effects order, pin, `paired` phase); failed
write (nothing, no effect, `saveFailed`, rolled back); Forget before completion of a refresh (commit nil); repeated
commit (nil, no effect); replacement (no `cancelReconnect`); refresh (cancelReconnect); Forget success order;
failed Forget (pin stays, no reset, no revoked, repeatable); Forget after completion; Forget of an unpinned id;
`acceptsMessage` truth table. The Mac side is the real `QrPairingResponder` and registry code; the phone is the
shared `QrTestPhone` (moved, not copied).

Results (VERIFIED):

| Run | Result |
|---|---|
| Android first run | 2 failed, 18 passed. Both were my test helper: `FlakyPreferences` returned the wrapped editor from chained `putString`, so `commit()` bypassed the override. Production not at fault; helper rewritten with its own editor |
| Android second run | 1 failed: my test asserted that a failed commit leaves no pin; `SharedPreferences` (and the helper) keep the in-memory change (O-1). Assertion removed with a comment; production unchanged |
| Android focused set | `TrustTransactionsTest` 14, `ForgetReliabilityTest` 6, `QrPairingInitiatorTest` 21, `QrPairingPhase2Test` 18, `QrPairingV1Test` 15, `IdentityTrustTest` 12 = **86**, 0 failures, 0 skipped |
| macOS focused set | **121** executed, 0 failures (`QrPairingResponderTests` 35, `QrPairingCompletionTests` 11, plus V1, Copy, TrustRegistry, IdentityTrust, MacIdentity) |

Commands: Android as in M2.1 with `--tests` for the classes above; macOS `swift test --filter` for the M2.1
classes plus `QrPairingCompletionTests`. Logs in the session scratchpad (`m23c-android-*.log`, `m23c-mac-*.log`).

Checks (VERIFIED): the new Mac source and tests contain no `import Network`, no `NW*`, no `PairingCoordinator`
and no `dev.bridgey.mac.trust` / `trusted-devices-v1`; every test registry uses its own service name with an
injected `persist:`. The stress test is supplementary; deterministic latch tests are the primary evidence.

## 6. What the tests do not cover (remaining risks)

- **Wiring.** That `PairingCoordinator.kt` / `Pairing.swift` call the units correctly (closure bodies, `current`
  capture, state install after `commitPin`) is covered only by diff review and hardware. UNKNOWN on hardware: not run.
- Android write branch order in `runQrHandshake` (commit → M6 → Finishing → handover): `QrPhoneFinish` not built.
- Scenario "handover step fails after the pin is written" (both platforms): stays in the coordinators.
- Scenario "delayed message after Forget" on Android: UNKNOWN; the gate for non-QR message kinds was not read.
  macOS covers only the guard predicate, not the call.
- macOS scenario 8 (duplicate `commitPin`): `replacePin` still runs before the responder check, as in production;
  for a refresh a duplicate would touch `lastSeen`. Unreachable in production (the responder yields `.write` once;
  INFERRED).
- No full test suite and no device test ran.

## 7. Separate finding F-1 (not fixed, not hidden): window after the Android completion guard

Where: `PairingCoordinator.completeIfConfirmed` (today lines ~4370–4440). INFERRED from reading the code; not
demonstrated by a test (a coordinator test cannot reach it).

1. Thread A (session completion): `trust.confirmSession(...)` returns true; the lock is released at its end.
2. Thread B (user taps Forget): `trust.forget(id)` removes the pin, then `resetDeviceState(id)` and
   `peers.session(id)?.let { endSession(it, Reconnect.NONE) }` remove the session from `peers`.
3. Thread A continues: updates status flows, calls `peers.markConnected(current)` (result ignored), then
   `registry.recordConnection`, `reconnectJobs`, diagnostics, `recomputeActivePeer()`, and
   `peerLifecycle.sessionStarted(id, current) { peers.connectedSession(id) === current }`.

Consequence (INFERRED): lifecycle/start events may fire for a session that was just removed, and
`mutableBlockedDeviceIds`/`mutableForgottenThere` clean-ups may run after the reset. `recordConnection` after
Forget finds no pin (the trust layer treats it as a metadata update of an unpinned id; effect not verified).
Whether the pin can reappear: no (`confirmSession` checked it under the lock and the later calls do not write a pin).

Not changed by this phase: the guard and its lock are identical; the seam neither fixes nor hides it (the lock
covers only the guard, as before). Recommended next steps (separate decision): (1) a coordinator-level test is not
possible today, so first read what `sessionStarted` and `markConnected` do for a removed session; (2) if it is a
real defect, make `markConnected`'s result decide (`if (!peers.markConnected(current)) return`) or hold the
decision to a single re-check after the lifecycle step; (3) security-reviewer on the result. macOS has no
equivalent window: the coordinator runs on `.main` (INFERRED).

## 8. Observations

- **O-1 (INFERRED from the `SharedPreferences` contract and the helper's behaviour):** a `commit()` that returns
  false has already applied the change in memory. After a failed Android QR pin write the in-memory pin may exist
  until the process restarts although the user is told the save failed. `replacePin` reports `Failed` and the
  coordinator ends the scan, but does not remove the in-memory pin. Same family as B-01. Not changed here.
- O-2: a failed macOS `commitPin` was verified to roll back (the Mac registry restores on a failed save).

## 9. For security-reviewer (exact production changes)

Please read, nothing else is changed in behaviour:
1. `TrustTransactions.kt` in full (about 60 lines).
2. `PairingCoordinator.kt`: deletion of `trustLock`; `trust` declaration after `registry`; `forget` (one line);
   `completeIfConfirmed` guard call (lambdas); `writeQrPin` body (anonymous `QrPinEffects`). Check that the three
   call sites use the one instance and that the lambdas only read.
3. `QrPairingCompletion.swift` in full (about 80 lines) and `Pairing.swift`: `forget(deviceID:)`,
   `completeQrPairing` (effects construction and `guard let`), first line of `receiveQr`.
4. Questions: is the order of `replacePin`, `pinWritten` and the effects preserved; can any trust check be
   skipped; does any lambda change state; F-1; O-1.
Per the owner's rule, no change is made on the basis of that review without a further approval. The review was
**not** started (agents are launched only on request).

## 10. Working tree and HEAD

- HEAD `74550de`, branch `feature/multi-mac-attention`; nothing committed, no stash/reset/clean/checkout.
- `git status --short`: 44 entries before, 50 after. The six additional entries are exactly the new untracked
  files: `TrustTransactions.kt`, `QrPairingCompletion.swift`, `FlakyPreferences.kt`, `TrustTransactionsTest.kt`,
  `QrTestPhone.swift`, `QrPairingCompletionTests.swift`. The earlier uncommitted work is preserved (compared with
  the status snapshot taken at the start). This report lives in the already untracked `docs/qr-pairing-v2/`
  folder, so it adds no entry.
- Existing files edited by this task: `PairingCoordinator.kt`, `Pairing.swift`, `QrPairingResponderTests.swift`
  (modified before) and `ForgetReliabilityTest.kt` (untracked since B-01). No unrelated file changed.
