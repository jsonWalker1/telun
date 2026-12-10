# M2.3d — Independent security review of the M2.3c coordinator test seams

> **Update 2026-12-08.** `QrRevocation`, `ForgetEffects` and `TrustTransactions.forget` described here were removed in the integration with Durable Forget (Forget is now run by `TrustLifecycle` on the Mac and by `DeviceForget` inside `TrustTransactions.underLock` on the phone). See `DURABLE_FORGET_INTEGRATION.md`.

Date: 2026-12-06. Read-only review of the working tree (HEAD `74550de`, branch `feature/multi-mac-attention`).
Reviewer: the main Claude session, by reading the code and the diff against HEAD. **No security-reviewer agent was
launched** (not requested). No code, test, build or commit was made. Not independent of the author of M2.3c in the
sense of a human cryptographic review.
Labels: **CONFIRMED** (read in the code, with place), **HYPOTHESIS** (derived, not demonstrated), **UNKNOWN**.
Nothing was run in this task; test results quoted come from M2.3c.

## 1. Executive summary

- **No finding of Critical or High severity.** M2.3c is a behaviour-preserving move: operation order, trust checks,
  lock scope, compare-and-set and error branches are the same on both platforms (CONFIRMED by reading each moved
  block, section 4).
- Five findings, all Low or Informational; none caused by the extraction (section 3). F-1 is real but smaller than
  M2.3c described in one place and larger in another: the lifecycle event is already guarded, but a **stale
  direct-call grant can be re-created after Forget** (R-1).
- O-1 is confirmed as a defect of the same family as B-01, outside the diff.
- Nothing in the new test helpers can be reached by production code (CONFIRMED).
- **Must be fixed before continuing:** nothing in M2.3c itself. Recommended before the next security-relevant
  work (separate decisions): R-1/F-1, O-1 (section 8).

## 2. Scope and method

Read: `TrustTransactions.kt` (whole), `git diff` of `PairingCoordinator.kt` (trust parts) and `Pairing.swift`,
`QrPairingCompletion.swift` (whole); and the surrounding code those depend on: `DeviceRegistry`/
`AndroidTrustRegistry` (`evaluate`, `remember`, `replacePin`, `remove`, `updateMetadata`), `PeerSessionManager`
(`markConnected`, `remove`, `connectedSession`), `PeerLifecycle.sessionStarted`, `endSession`,
`BridgeySettings.removeDevice/setDirectCallDevice`, `MacTrustRegistry.replacePin/remember`, `DeviceRegistry.forget`
(Mac). Not read: every message handler of the Android coordinator (UNKNOWN items marked).

## 3. Findings

| # | Severity | Status | Title |
|---|---|---|---|
| R-1 | Low (Medium if the window is reachable in practice) | HYPOTHESIS (code order CONFIRMED, interleaving not demonstrated) | Forget between the guard and `setDirectCallDevice` can restore the direct-call grant of a forgotten Mac (part of F-1) |
| R-2 | Informational | CONFIRMED | `completeIfConfirmed` ignores the result of `peers.markConnected`; later steps run for a removed session (rest of F-1) |
| R-3 | Informational | CONFIRMED | O-1 as analysed in section 7: a failed `replacePin` commit leaves the pin in memory (outside the diff) |
| R-4 | Informational | CONFIRMED | macOS `commitPin` writes the registry before the responder is asked, as before; a duplicate call can touch the pin (unreachable per INFERRED) |
| R-5 | Informational | CONFIRMED | The seam's coverage is not the wiring: the coordinators' use of the units has no test (documented in M2.3c) |

No finding is caused by M2.3c. R-1, R-2, R-3 and R-4 exist in HEAD or in the earlier uncommitted B-01/B-02 work too.

### R-1 — stale direct-call grant after a Forget in the F-1 window (Low, HYPOTHESIS)

Place: `PairingCoordinator.kt`, `completeIfConfirmed`, after `trust.confirmSession(...)` returns true:
`if (settings.state.value.directCallDeviceId == null) settings.setDirectCallDevice(id)`; and `forget` →
`resetDeviceState` → `settings.removeDevice(deviceId)` (`BridgeySettings.kt`, removes `directCallDeviceId` when it
equals the id, lines 272–286).

Interleaving: (1) completion thread passes the guard; (2) the user's Forget runs `trust.forget` and
`resetDeviceState`, which clears `directCallDeviceId` if it pointed at this Mac, then ends the session; (3) the
completion thread reaches `setDirectCallDevice(id)`: `directCallDeviceId` is now null, so it is set to the
forgotten Mac's id. Result: the grant of `AS_SET` (`CallRequestGate.kt:15`: `sender == directCallDeviceId`)
survives Forget for an id that is no longer pinned. It takes effect for a session of that id: a re-pair of the same
Mac id (QR) would inherit a direct-call grant the user did not give again.
Evidence for the order: the lines are in `completeIfConfirmed` after the guard and after `mutable*` updates; the
guard's lock is released before them. Not verified: how long the window is on a device (UNKNOWN), and whether
another place clears the id on re-pair (not found by `rg directCallDeviceId`).
Not caused by M2.3c: the same statements ran after the same lock release before the extraction.

### R-2 — result of `markConnected` ignored (Informational, CONFIRMED)

`peers.markConnected(current)` returns false for a removed session (`DeviceCore.kt:370`, `entryLocked(session) ?:
return false`); the code continues with `registry.recordConnection`, `reconnectJobs`, diagnostics, link outage
records, `recomputeActivePeer()`, then `peerLifecycle.sessionStarted(id, current) { peers.connectedSession(id) ===
current }`.
Assessment of what is **already safe** (corrects M2.3c section 7, which said a lifecycle event may fire for a
removed session): `sessionStarted` re-checks `isCurrent()` inside the `PeerLifecycle` lock
(`DeviceCore.kt:672–678`); after Forget `peers.connectedSession(id)` is null, so no `sessionStarted` is emitted.
The opposite order (event emitted, then Forget) is consistent: `endSession` calls `peerLifecycle.sessionEnded` for
the same session. `registry.recordConnection` → `updateMetadata` returns false when no pin exists
(`DeviceCore.kt:118`), so it cannot resurrect metadata or a pin (CONFIRMED). What remains is R-1 and cosmetic work
for a dead session (diagnostics, `recomputeActivePeer` over `peers`, no pin).

### R-3 — O-1 (see section 7)

### R-4 — duplicate `commitPin` on macOS (Informational)

`QrCompletion.commitPin` calls `registry.replacePin` first and `responder.pinWritten` second, exactly as the old
code. A second call with the same `QrPinWrite` for `expected: .key(K)` would pass compare-and-set and write
`lastSeen` and `verifiedPlatform` again, then `pinWritten` returns false (handshake consumed) and the coordinator
closes the session with `save_failed`. The key cannot change (compare-and-set against `expected`, same key). Calls
come only from `performQr` for a `.write` reply, which the responder yields once (INFERRED). A guard before the
write would be a behaviour change; none was made.

### R-5 — wiring untested (Informational)

The closure bodies in `Pairing.swift` and `PairingCoordinator.kt` and the capture of `current` are checked only by
this review and hardware. Read: the closures contain exactly the old statements (section 4).

## 4. Answers to the ten questions

**1. Was the exact order of operations preserved? — Confirmed.**
- Android `writeQrPin`: before `replacePin` (lock) → diagnostics → `Failed` returns false → end session + end pending
  dials → reset on `Replaced` → true. After: `commitQrPin` has `replacePin` (lock) → `effects.recorded` → `Failed`
  returns false → `effects.endSessionsOf(id)` → `resetDeviceState` on `Replaced` → true. The effect bodies are the old
  statements verbatim (`PairingCoordinator.kt`, `writeQrPin`).
- Android `forget`/`completeIfConfirmed`: the same expression inside the same lock (section 4, Q3). The write
  `qrPaired || remember` became `!writesPin() || remember` with `writesPin = !qrPaired`: equivalent by Boolean
  algebra.
- macOS `completeQrPairing`: before `replacePin` → `pinWritten` guard → `qrLockedSession = nil` → end pending dials
  → end connected session if not current → `replaced ? reset : cancelReconnect` → `trustedDeviceIDs` → `peersChanged`.
  After: `commitPin` replacePin → `pinWritten` → effects in the same order (`pinWritten`, `endOtherSessions`
  (pending then connected), `resetDeviceState`/`cancelReconnect`, `trustChanged`). The old unreachable `case .failed:
  return` became `return nil`; it is behind `pinWritten(.failed) == false` in both versions, so unreachable in both.
- macOS `forget`: failure branch order NSLog → trustedDeviceIDs → end session → failureMessage + refreshState;
  success: trustedDeviceIDs → reset → end session → NSLog. `ForgetEffects` has `logFailed` first for that reason.

**2. Are all trust checks in the right place? — Confirmed.** The three checks stay in one lock with their writes:
`ownsDeviceId`, evaluate-must-be-TRUSTED for confirmed-paired and QR sessions, `remember` only for non-QR
(`TrustTransactions.confirmSession`, `forget`, `commitQrPin`). On macOS the compare-and-set is inside
`MacTrustRegistry.replacePin` (unchanged); the responder check follows as before. No check moved across the lock or
the commit.

**3. Is `trustLock` used as safely as before? — Confirmed, with one cosmetic change.** One lock object, now
`TrustTransactions.lock`; `rg trustLock` finds only a comment. The three users are the same three sites. `forget`
and `confirmSession` hold the lock over the same operations. `commitQrPin` holds it only over `replacePin`; the
effects run outside it (verified in a test too). Lock order: `TrustTransactions.lock` → `AndroidTrustRegistry`
monitor (`@Synchronized`) and → `PeerSessionManager` monitor (lambda `peers.deviceId(current)`). Reverse order
(registry or `PeerSessionManager` calling into a coordinator that takes the trust lock): not found; those classes
do not call back (CONFIRMED for `PeerSessionManager` methods read). Callers of `completeIfConfirmed` read
(`PairingCoordinator.kt` ~3434, 4359, 4389, 4730, 4999) do not hold `coreLock` or `synchronized(current)` when
calling (the `synchronized(current)` blocks end before). Other lock holders around callers: UNKNOWN for callers
reached through paths not read.

**4. Can the lambdas in `confirmSession` cause reentrancy, deadlock or a behaviour change? — No (Confirmed for the
production lambdas).** `ownsDeviceId = { peers.deviceId(current) == id }` (takes the `PeerSessionManager` monitor,
no coordinator call), `mustBePinned = { current.confirmedAsPaired || current.qrPaired }` and
`writesPin = { !current.qrPaired }` read `@Volatile` fields (`PairingCoordinator.kt` 5258, 5279). No network, no
mutation. Evaluation order and short-circuit are unchanged, and the reads happen inside the lock where they did
before. A future lambda that blocks or calls back into the coordinator could deadlock; the KDoc states the
restriction, nothing enforces it (Informational).

**5. Can a concurrent Forget cause acceptance of an already revoked identity? — No for the pin (Confirmed).** The
guard of a confirmed-paired or QR session needs `evaluate == TRUSTED` under the lock, so after a completed Forget it
fails; a non-paired session's `remember` needs a non-mismatching identity but a Forget that happened first leaves
the id UNKNOWN, and `remember` would then create a pin (this is the old behaviour for a first pairing over TCP;
the QR-only build, §8.2, refuses unknown devices earlier, outside this diff: UNKNOWN whether the code path
`!mustBePinned` is reachable in the shipped build). A Forget *after* the guard is the F-1 window: the pin stays
removed (nothing after the guard writes a pin; `updateMetadata` refuses without a pin) but the session may briefly
act as connected and R-1 applies. macOS: all on `.main` (INFERRED); no equivalent window.

**6. Is Trust Registry compare-and-set preserved? — Confirmed.** `AndroidTrustRegistry.replacePin` and
`MacTrustRegistry.replacePin` were not edited in M2.3c; both callers pass the same arguments
(`write.deviceId, expectedKey/expected, identityKey, name, now/verifiedPlatform`). Mac rolls back in memory on a
failed Keychain write (`MacTrustRegistry.swift` ~100–104). Android does not (R-3).

**7. Can a repeated call or a late message cause an unwanted state change? — No new path (Confirmed for the diff).**
Repeated `commitPin` (macOS) is R-4; repeated `commitQrPin` (Android) fails compare-and-set when the pin exists
(`expectedKey = null`) and runs no effect beyond the diagnostics record. A late QR message: the first guard of
`receiveQr` is the same predicate. Late non-QR messages after Forget on Android: UNKNOWN (gate not read); the code
comment at `DeviceCore.kt:626` says the sender is resolved only for a connected session, which would drop them
(INFERRED).

**8. Are the new macOS units isolated from the production Keychain and a listener? — Confirmed.**
`QrPairingCompletion.swift` imports only `Foundation`; no `Network`, no `NW*`, no coordinator type, no Keychain
call. The tests create `MacTrustRegistry(service: "dev.bridgey.tests.qrcompletion.<uuid>", migrating: [], persist:)`
with an injected `persist`, never the item `dev.bridgey.mac.trust`. `rg` for `dev.bridgey.mac.trust`,
`trusted-devices-v1`, `import Network`, `NW`, `PairingCoordinator` in the new Mac source and tests found nothing.
Unknown: whether `MacTrustRegistry.init` reads the Keychain under the *test* service name (it does, harmless, empty,
the same as the existing tests).

**9. Did the error branches, rollback or cleanup change? — No (Confirmed).** Failed pin write: Android returns false
after `recorded(Failed)` with no other effect; macOS returns nil, the coordinator runs its unchanged `save_failed`
branch (`diagnostics`, `performQr(.close(.failed))`). Failed Forget: same effects as B-02. Rollback is inside the
registries, untouched. One cosmetic difference: the macOS closures use `[unowned self]`/`[unowned current]`; they run
synchronously inside the call, so the objects are alive (INFERRED; a stored closure would be a risk, none is stored:
`QrTrustEffects`/`ForgetEffects` are local values).

**10. Can the test helpers bypass production checks? — No (Confirmed).** `FlakyPreferences` and `QrTestPhone` live in
the test source sets. Production has no constructor default or hook for tests: `TrustTransactions(registry)` takes
only the registry, the `QrPinEffects`/`QrTrustEffects`/`ForgetEffects` are passed by the coordinator, none has a
default. The interfaces are `internal`; the Swift structs are module-internal (`@testable` import in tests).
Remaining exposure: any code in the module could pass its own effects to `QrCompletion.commitPin`, but the registry
write and responder check are inside, so effects cannot skip them.

## 5. Synchronisation and order check (summary)

| Unit | Lock / thread | Before | After | Verdict |
|---|---|---|---|---|
| Android forget | `trustLock` | `synchronized(trustLock) { registry.forget }` | `trust.forget` same body | same |
| Android guard | `trustLock` | one `synchronized` expression | one `synchronized` expression, lambdas read inside | same |
| Android pin write | `trustLock` over `replacePin` only | effects after lock | effects after lock | same |
| macOS | `.main` serial | sequential statements | sequential effects | same |

Readers of the session table inside the trust lock are `peers.deviceId(current)` only. No lock is taken while
calling effects.

## 6. Test support

`FlakyPreferences.onCommit` runs inside `commit()` and exists only in the test sources. The Android lock tests hold
the lock via the guard lambda or the storage hook and use bounded waits; a failure of a latch makes the test fail
rather than hang for long (`await` with 5 s timeouts). The stress test is supplementary. `QrTestPhone` was moved,
not rewritten; it drives the real responder.

## 7. F-1 and O-1 assessment

**F-1.** M2.3c did not change or hide it: the guard and its lock are identical and the lines after the lock are
untouched (diff). Corrected assessment: (a) the lifecycle event for a removed session **cannot** fire, because
`sessionStarted` has an `isCurrent` check inside its own lock; (b) pins and metadata cannot be resurrected
(`updateMetadata` refuses without a pin); (c) the real residual is R-1 (the direct-call grant) plus cosmetic
processing of a dead session (R-2). Impact today: Low; Medium if the grant is considered a security grant, since it
bypasses the user's new decision after Forget. Likelihood: a narrow window (milliseconds, between a lock release and
a few `StateFlow` updates), and a Forget at that moment. UNKNOWN: the real duration on a device. Not fixed.
Possible fix for a later decision (not applied): decide on `peers.markConnected(current)` returning false and return
before the later steps; or a second `peers.connectedSession(id) === current` check before `setDirectCallDevice`.

**O-1.** CONFIRMED as to the code path and INFERRED as to the platform contract. `AndroidTrustRegistry.replacePin`
(`DeviceCore.kt:171–195`) builds one editor, calls `.commit()`, calls `publish()` **before** looking at the result
and returns `Failed` if `stored` is false; there is no restore, unlike `remove` (B-01 fix). Android's
`SharedPreferences.commit()` updates the in-memory map before writing to disk, so after a failed commit the
registry can report the new pin (`publish()` reads the preferences) while the caller was told `Failed`. Effects:
`commitQrPin` returns false, the coordinator ends the scan with `SAVE_FAILED`, and the pin stays trusted in memory
until the process ends (and may even be on disk if the failure was partial). So the user sees "not saved" but the
Mac is trusted (for a new pin) or the key replaced (a replacement) in the running process. This is stronger than
B-01 because the pin written was not confirmed by the user's later action. Not caused by M2.3c; M2.3c's
`FlakyPreferences` makes it visible and the test comment documents it. A fix would copy the `remove` pattern:
restore the previous values on a failed commit and republish. Not applied. Likelihood: failed commit is rare
(disk full, I/O error). UNKNOWN on device.

## 8. What must be fixed before continuing

- **Nothing in the M2.3c diff blocks continuing**; its tests are valid evidence for the units.
- Recommended, in this order, each as a separate decision with its own tests:
  1. **O-1** (restore on a failed `replacePin` commit): same pattern as B-01, covered by the new
     `FlakyPreferences` and `TrustTransactionsTest` (the assertion removed in M2.3c can come back).
  2. **R-1/R-2** (F-1): decide on the result of `markConnected`; add a test at the unit level only if the decision
     moves the check into a testable unit.
  3. Read the Android gate for non-QR messages after Forget (UNKNOWN in section 4, Q7).
- `QrPhoneFinish` can proceed independently of these.
- A human cryptographic review remains outstanding for the whole QR/handshake work; this review is not a
  replacement.

## 9. State of the tree

HEAD `74550de`; branch `feature/multi-mac-attention`; nothing committed, stashed, reset or changed by this review
except this new report in the already untracked `docs/qr-pairing-v2/` folder. The 50 status entries of M2.3c are
preserved.
