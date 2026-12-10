# M2.3b: coordinator test-seam design

Date: 2026-12-05. **Design only.** Nothing was implemented, no production code or test was changed, nothing
was built or run, nothing was committed; the branch (`feature/multi-mac-attention`, HEAD `74550de`) and all
uncommitted changes are untouched. This is the only new file.

It turns the options of `M2_3A_COORDINATOR_TEST_SEAM_ANALYSIS.md` into a concrete, smallest-scope plan, under
the owner's decision: a minimal production change is allowed for testability only; behaviour and security
checks must not change or move; no second implementation of the pairing sequence for tests; tests must
exercise the real production logic; JVM unit tests on Android, ordinary Swift tests on macOS; no
`androidTest`; every production change needs a stated reason and a test that needs it.

## Labels

VERIFIED (read in source this session), INFERRED (derived, reasoning given), PROPOSED (design, not
decided), UNKNOWN (not established).

**Line numbers.** M2.3a quoted line numbers read before the B-01/B-02 Forget edits; the lines below
position 1313 (Android) and 1028 (Mac) have shifted by 13. This document uses the current numbers:
Android `PairingCoordinator.kt`: `forget` 1313, `resetDeviceState` 1337, `completeIfConfirmed` 4371 (guard
4402, `markConnected` 4421, `sessionStarted` 4437), `runQrHandshake` 4560 (write branch 4630 to 4637),
`writeQrPin` 4691, `continueQrSession` 4715, `trustLock` declared 559. macOS `Pairing.swift`: `forget` 1028,
`resetDeviceState` 1053, `receiveQr` 2933, `performQr` 2957, `completeQrPairing` 2985.

## 1. Design principles

1. **Move, never rewrite.** Each seam is the existing statements moved, in the same order, under the same lock
   or queue, into a small `internal` unit; the coordinator calls the unit. A reviewer can diff old against new
   and see that nothing else changed.
2. **Effects are parameters, trust decisions are not.** Whatever touches sessions, state, UI or diagnostics is
   passed in as a function; the registry call, the compare-and-set, the lock and the ordering stay inside the
   unit and have no defaults that could skip them.
3. **Only what a test needs.** Each unit exists because a named scenario cannot be tested without it.
4. **No test-only paths.** The unit the test calls is the unit the coordinator calls.
5. **Honest residual.** The call from the coordinator into the unit stays covered only by review and the
   hardware checklist. Every report must say so.

## 2. Current facts that fix the design

| Fact | Evidence |
|---|---|
| Android `trustLock` has exactly three users: `forget` (1319), the guard in `completeIfConfirmed` (4402), and `writeQrPin` (4692) | VERIFIED (`rg trustLock`) |
| The guard block is `peers.deviceId(current) == id && (!(current.confirmedAsPaired \|\| current.qrPaired) \|\| registry.evaluate(id, key) == TRUSTED) && (current.qrPaired \|\| registry.remember(id, current.peerName, key))` under `synchronized(trustLock)` | VERIFIED (4402 to 4406) |
| After the guard, outside the lock: `peers.markConnected(current)` (4421, result ignored), `registry.recordConnection`, `peerLifecycle.sessionStarted` | VERIFIED |
| `PeerSessionManager.markConnected` returns `false` for a removed session and does nothing | VERIFIED (`DeviceCore.kt:370`) |
| `writeQrPin`: `replacePin` under `trustLock`; then a diagnostics line; then on `Created/Refreshed/Replaced` end the connected session of that Mac and the pending sessions expecting it; on `Replaced` `resetDeviceState`; `Failed` returns false before any effect | VERIFIED (4691 to 4708) |
| Android write branch order: generation check, `writeQrPin`, on failure `qrFail(SAVE_FAILED)`; then `send(M6)`, state `Finishing`, `handedOver = true`, `qrSocket = null`, `qrMode = null`, then `handle(..., qr = handOver())` | VERIFIED (4629 to 4637) |
| macOS coordinator work runs on `.main` (listener `:3651`, connection `:3777`); QR timers and observers on `.main` | VERIFIED |
| macOS `completeQrPairing` order: `registry.replacePin`; `qrResponder.pinWritten` (false: record, close, return); `qrLockedSession = nil`; end other pending sessions expecting the id; end the session of that id if it is not this one; on `.replaced` `resetDeviceState` else cancel the reconnect; `trustedDeviceIDs = registry.trustedDeviceIDs`; `bleCentral?.peersChanged()`; then install the v1 key and session id, `identify`, `completeIfConfirmed` | VERIFIED (2985 to 3030) |
| `MacTrustRegistry(service:account:migrating:persist:)` already takes a test `persist`, and its `init` reads the Keychain only under the given (unique test) service name; with `persist` set it never writes | VERIFIED (`MacTrustRegistry.swift:43 to 54`, `save()`) |
| `PairingCoordinator.init` on macOS creates the real `MacTrustRegistry()`, starts a real `NWListener` on 42458 and touches notifications; no test constructs it | VERIFIED |
| Android tests have `InMemoryPreferences` (shared, `MultiDeviceCoreTest.kt:542`) and a private `FlakyPreferences` in `ForgetReliabilityTest.kt` | VERIFIED |
| macOS `QrPairingResponderTests` holds a private `Phone` helper (a complete test phone built from the protocol core) | VERIFIED |

## 3. Android design

### 3.1 New unit: `TrustTransactions`

New file `android/app/src/main/java/dev/bridgey/android/TrustTransactions.kt`:

```kotlin
internal class TrustTransactions(private val registry: DeviceRegistry, private val lock: Any = Any()) {
    /** QR pin write (was writeQrPin). Only replacePin is under the lock; the effects run after it, outside. */
    fun commitQrPin(write: QrPhonePinWrite, nowMillis: Long, effects: QrPinEffects): Boolean
    /** Forget (was the synchronized block in PairingCoordinator.forget). false = pin still stored. */
    fun forget(deviceId: String): Boolean
    /** The completion guard (was the synchronized block in completeIfConfirmed). */
    fun confirmSession(ownsDeviceId: () -> Boolean, mustBePinned: () -> Boolean, writesPin: () -> Boolean,
                       deviceId: String, identityKey: String, name: String): Boolean
}
internal interface QrPinEffects {   // all effects stay in the coordinator
    fun recorded(result: PinWriteResult)          // the diagnostics line
    fun endSessionsOf(deviceId: String)           // the connected session and the pending dials expecting it
    fun resetDeviceState(deviceId: String)
}
```

Behaviour by construction (PROPOSED bodies; each is the existing code moved):

- `commitQrPin`: `val result = synchronized(lock) { registry.replacePin(write.deviceId, write.expectedKey, write.identityKey, write.name, nowMillis) }`;
  `effects.recorded(result)`; `Failed` returns `false` before any other effect; otherwise
  `effects.endSessionsOf(id)`; if `result is Replaced` then `effects.resetDeviceState(id)`; return `true`.
  This is the order of today's `writeQrPin`.
- `forget`: `synchronized(lock) { registry.forget(deviceId) }`.
- `confirmSession`: `synchronized(lock) { ownsDeviceId() && (!mustBePinned() || registry.evaluate(deviceId, identityKey) == TrustEvaluation.TRUSTED) && (!writesPin() || registry.remember(deviceId, name, identityKey)) }`.
  `mustBePinned` is `current.confirmedAsPaired || current.qrPaired`; `writesPin` is `!current.qrPaired`
  (`qrPaired || remember` is `!writesPin || remember`). The flags are lambdas so they are read inside the lock
  exactly where they are read today; the short-circuit order is unchanged.

### 3.2 Files and methods touched

| File | Change | Reason |
|---|---|---|
| new `TrustTransactions.kt` | the class and `QrPinEffects` above | scenarios 2, 3, 7, 8 need the registry call, the lock and the effect ordering callable without a coordinator |
| `PairingCoordinator.kt:559` | delete `private val trustLock = Any()` | the lock moves into `TrustTransactions` (one owner, three users) |
| `PairingCoordinator.kt` after the `registry` declaration (about 586) | `private val trust = TrustTransactions(registry)` | must come after `registry` (property initialisation order) |
| `forget` (1313): `val removed = synchronized(trustLock) { registry.forget(deviceId) }` | `val removed = trust.forget(deviceId)` | same lock, same call |
| `completeIfConfirmed` (4402 to 4406) | `val pinned = trust.confirmSession(ownsDeviceId = { peers.deviceId(current) == id }, mustBePinned = { current.confirmedAsPaired \|\| current.qrPaired }, writesPin = { !current.qrPaired }, id, key, current.peerName)` | same block, same order |
| `writeQrPin` (4691) | keep the method; body becomes `trust.commitQrPin(write, System.currentTimeMillis(), object : QrPinEffects { ... })` with the three effect bodies being today's lines (the diagnostics record; the two `peers`/`endSession` statements; `resetDeviceState`) | scenarios 2, 8 need the order of effects |
| `AppState.kt`, `DeviceCore.kt`, `QrPairingInitiator.kt` | none | |

No other production file changes. `DeviceRegistry`, `AndroidTrustRegistry` and the initiator are untouched.

### 3.3 Optional phase 2: `QrPhoneFinish` (scenario 5 on Android)

The write branch order (4629 to 4637) cannot be tested through `TrustTransactions`. Extract it only if the
owner wants scenario 5 covered on Android:

```kotlin
internal class QrPhoneFinish(
    private val commit: (QrPhonePinWrite) -> Boolean,   // = writeQrPin
    private val sendM6: () -> Unit,
    private val enterFinishing: (String) -> Unit,       // state Finishing, handedOver, socket and mode cleared
    private val startSession: () -> Unit,               // handle(socket, ..., qr = initiator.handOver())
) { fun finish(write: QrPhonePinWrite): Boolean }       // commit, then sendM6, then enterFinishing, then startSession
```

Behaviour: `finish` returns `false` after a failed `commit` having called nothing else. `runQrHandshake` keeps
the generation check before it and the `qrFail(SAVE_FAILED)` after it, the replace-confirmation wait and the
watcher before it. The risk of this phase is higher (the lambdas capture the socket and the state); it is listed
separately so that it can be refused without losing the rest.

### 3.4 What stays untouched on Android

`runQrHandshake`'s read loop, the replace-confirmation watcher, `continueQrSession`, `handle`, `identify`,
`endSession`, `resetDeviceState`, the 15 s watchdog and every timer. They remain covered by hardware and review.

## 4. macOS design

### 4.1 New units in one file without any `Network` import

New file `macos/Sources/BridgeyMac/QrPairingCompletion.swift` (no `import Network`, no `NW*` type, no
`PairingCoordinator` reference, so a test that uses it cannot start a listener):

```swift
/// The trust step of PAIRED and the revocation step of Forget, moved unchanged out of PairingCoordinator.
struct QrTrustEffects {
    var pinWritten: () -> Void                     // qrLockedSession = nil
    var endOtherSessions: (String) -> Void         // pending dials expecting the id; the connected session if not this one
    var resetDeviceState: (String) -> Void
    var cancelReconnect: (String) -> Void
    var trustChanged: () -> Void                   // trustedDeviceIDs refresh and bleCentral?.peersChanged()
}
enum QrCompletion {
    /// nil: the pin was not written and nothing else happened. Otherwise the stored deviceID.
    static func commitPin(_ write: QrPinWrite, registry: DeviceRegistry, responder: QrPairingResponder,
                          effects: QrTrustEffects) -> String?
}
struct ForgetEffects {
    var trustChanged: () -> Void
    var endLiveSession: () -> Void
    var resetDeviceState: () -> Void
    var reportFailure: (_ name: String?) -> Void   // NSLog, failureMessage, refreshState
    var logRevoked: () -> Void
}
enum QrRevocation {
    /// true when the pin is gone. The responder's deviceForgotten call stays in the coordinator, before this.
    static func forget(_ deviceID: String, registry: DeviceRegistry, effects: ForgetEffects) -> Bool
}
extension QrSessionRules {
    /// The first line of receiveQr: a message for a closing or no-longer-registered session is dropped.
    static func acceptsMessage(closing: Bool, registered: Bool) -> Bool { !closing && registered }
}
```

`commitPin` body is lines 2986 to 3010 in order: `registry.replacePin(...)`; `responder.pinWritten(result)`
(false: return `nil`); `effects.pinWritten()`; `effects.endOtherSessions(id)`; `.replaced` ? `effects.resetDeviceState(id)` :
`effects.cancelReconnect(id)`; `effects.trustChanged()`; return `id`. The coordinator keeps the failure branch
(diagnostics `save_failed`, `performQr(.close(.failed))`) and everything from `current.qrMode = false` on
(install key and session id, `identify`, `completeIfConfirmed`, `refreshState`).

`forget` body is today's tail of `forget(deviceID:)` after the responder call: read the name; `registry.forget`;
false: `trustChanged`, `endLiveSession`, `reportFailure(name)`, return `false`; true: `trustChanged`,
`resetDeviceState`, `endLiveSession`, `logRevoked`, return `true`. The order of the two branches is exactly the
B-02 code.

### 4.2 Files and methods touched

| File | Change | Reason |
|---|---|---|
| new `QrPairingCompletion.swift` | the types above | scenarios 1 to 3, 5, 8 need the registry call and its effect order callable without the coordinator |
| `Pairing.swift` `completeQrPairing` (2985) | lines 2986 to 3010 replaced by `guard let id = QrCompletion.commitPin(write, registry: registry, responder: qrResponder, effects: ...) else { <the existing failure branch>; return }` | same order |
| `Pairing.swift` `forget(deviceID:)` (1028) | the tail after the responder call replaced by `QrRevocation.forget(...)` | same order |
| `Pairing.swift` `receiveQr` (2933) | first guard line calls `QrSessionRules.acceptsMessage(closing:registered:)` | scenario 6 |
| `QrPairingResponder.swift` | none (`QrSessionRules` is an `enum` in the same file; the extension goes in the new file) | |
| `MacTrustRegistry.swift`, `DeviceCore.swift` | none | already injectable through `persist:` |

### 4.3 Not touching the Keychain and not starting a listener (acceptance, section 8)

Tests build `MacTrustRegistry(service: "dev.bridgey.tests.<uuid>", migrating: [], persist: { _ in ... })` as the
existing tests do: the real Keychain item `dev.bridgey.mac.trust` is never named. No test constructs
`PairingCoordinator`; the new file does not import `Network`. Acceptance includes two checks that make this
mechanically verifiable (section 8).

### 4.4 What stays untouched on macOS

`receiveQr` beyond its first guard, `performQr`, the handover part of `completeQrPairing`, `identify`,
`endSession`, `completeIfConfirmed`, observers, timers, UI. Covered by hardware and review.

## 5. Test scenarios

"Network" below means the effect the unit is responsible for; the real socket traffic is outside both seams
(only the optional Android phase 2 touches M6).

### 5.1 Android (`TrustTransactionsTest`, JVM; registry over `InMemoryPreferences` or the shared flaky preferences)

| # | Scenario | Initial state | Action | Expected result | Registry writes | Network | Session state | Connection end |
|---|---|---|---|---|---|---|---|---|
| 1 | Successful pairing | no pin; a `FakeSession` pending for the Mac in a real `PeerSessionManager` | `commitQrPin(write(expectedKey = null))` then `confirmSession(qr)` | `true`; the guard is `true` | one pin `Created` | none in the unit | effects: `recorded(Created)`, `endSessionsOf(id)` once, no reset | the effect ends older sessions only |
| 2 | Pin write fails | no pin; preferences whose `commit()` returns false | `commitQrPin` | `false` | none persisted; no pin visible | none | effects: `recorded(Failed)` only; no `endSessionsOf`, no reset | none |
| 3 | Forget during finishing | pin written (Created) | `forget(id)`; then `confirmSession(qr, mustBePinned = true)` | `forget` true; guard `false` | pin removed | none | the session cannot complete | the coordinator would close it (outside the unit) |
| 3b | Forget before commit (refresh) | pin K present | `forget`; then `commitQrPin(expectedKey = K)` | `false` | none | none | no effects after `recorded(Failed)` | none |
| 4 | Pin written, completion fails | pin Created | `confirmSession(ownsDeviceId = false)` (a replaced session) | `false` | no write by the guard; the pin remains | none | pin stays (B-03 behaviour at trust level) | none |
| 5 | Handover only after success | phase 2 only: `QrPhoneFinish` with recording lambdas | failing commit; then succeeding commit | failing: nothing else called; succeeding: order `commit, sendM6, enterFinishing, startSession` | as commit | M6 only after a successful commit | handover only after it | none |
| 6 | Delayed message after Forget | not testable now | the gate for non-QR kinds on a removed session was not read (UNKNOWN); analyse first (open question 7) | | | | | |
| 7 | Two concurrent operations | (a) guard holding the lock; (b) commit holding the lock in `commit()` | (a) thread A in `confirmSession` blocked on a latch inside `ownsDeviceId`; thread B `forget`; (b) commit blocked inside a storage hook while B forgets | B does not complete until A releases (checked with a bounded wait); afterwards the registry and the results are consistent | at most the writes of A then B | none | forget after the guard leaves no pin; guard after forget is `false` | none |
| 7b | Stress | pin K; refresh write | N iterations of `commitQrPin(expected K)` against `forget` with a start barrier | final state has no pin in every interleaving; if the commit result is `Failed` then forget returned `true`; no exception | as above | none | | |
| 8 | Repeated completion | pin Created | the same `commitQrPin` again | `false` (expected absent but present); effects: `recorded(Failed)` only | none | none | no second `endSessionsOf` | none |
| 9 | Replacement | pin K; write with another key (expected K) | `commitQrPin` | `true`; effects in order `recorded(Replaced)`, `endSessionsOf`, `resetDeviceState` | pin replaced, old metadata dropped | none | | |

### 5.2 macOS (`QrPairingCompletionTests`, ordinary XCTest; no coordinator, no listener)

| # | Scenario | Initial state | Action | Expected result | Registry writes | Network | Session state | Connection end |
|---|---|---|---|---|---|---|---|---|
| 1 | Successful pairing | responder driven by the shared test phone to the `.write` reply; empty registry | `commitPin(write, ...)` | returns the id; responder `paired`; effects in order `pinWritten`, `endOtherSessions`, `cancelReconnect`, `trustChanged` | one pin created | none | no reset | other sessions of the id ended (by the effect) |
| 2 | Pin write fails | `persist` returns false | `commitPin` | `nil`; responder `ended(.saveFailed)` | none persisted | none | no effect except none called | none |
| 3 | Forget before completion (refresh) | pin K in the registry; mode `new` same key | `QrRevocation.forget`; then `commitPin(expected K)` | forget true; commit `nil`; responder `saveFailed` | pin removed; no write by the commit | none | | none |
| 3b | Forget after completion | pin written | `QrRevocation.forget` | true; effects `trustChanged`, `resetDeviceState`, `endLiveSession`, `logRevoked` | pin removed | none | reset | live session ended |
| 3c | Forget fails | pin present; `persist` false | `QrRevocation.forget` | false; effects `trustChanged`, `endLiveSession`, `reportFailure(name)`; no reset, no `logRevoked` | none persisted | none | still paired | live session ended (B-02) |
| 4 | Pin written, handover step fails | pin written; responder `paired` | the handover lives in the coordinator | **not covered** (the failing step is `identify` or `completeIfConfirmed`) | pin remains | | | listed as residual |
| 5 | Handover only after success | failing `commitPin` returns `nil` | check that no effect ran | `nil`; zero effect calls | none | none | | none (the coordinator's `guard let` is wiring, not unit-testable) |
| 6 | Delayed message after Forget | session removed or closing | `QrSessionRules.acceptsMessage(closing:registered:)` over the four inputs | true only when open and registered | none | none | | |
| 7 | Two operations | all calls on `.main` | sequence both orders (commit then forget, forget then commit) | final registry state and results as scenarios 1 and 3 | | | | no data race (main queue, INFERRED) |
| 8 | Repeated completion | responder already `paired` | `commitPin` again with the same write | `nil`; no effects; **the registry is still written first** (`replacePin` precedes `pinWritten` in today's code): a duplicate would touch `lastSeen` | `refreshed` write for an expected key; `failed` for expected absent | none | | none; unreachable in production because the responder yields `.write` once (INFERRED) |
| 9 | Replacement | repair with another key | `commitPin` | id; effects `pinWritten`, `endOtherSessions`, `resetDeviceState`, `trustChanged` (no `cancelReconnect`) | pin replaced | none | reset | |

### 5.3 Test support changes (tests only)

| Change | Reason |
|---|---|
| Move the Android private `FlakyPreferences` from `ForgetReliabilityTest.kt` to a shared test file and add an `onCommit` hook | scenario 7 needs a storage hook that blocks inside `commit()`; both tests use it |
| Move the macOS private `Phone` helper (and `sent`, `prompt`, `complete`) from `QrPairingResponderTests.swift` into a shared test-support file | the completion tests need a phone that drives the responder to `.write`; no second copy of the protocol logic |

Both moves must leave the existing counts unchanged (Android 72, macOS 110) before anything else is added.

## 6. Security evaluation of each seam

Questions: does it reorder operations; can it bypass a trust check; does it change synchronisation; can a test
see different behaviour from production; could it hide a race; can the production code still be audited easily.

| Seam | Reorders? | Bypass trust check? | Changes synchronisation? | Test sees different behaviour? | Could hide a race? | Auditable? |
|---|---|---|---|---|---|---|
| `TrustTransactions.commitQrPin` | no (same statements; effects stay after the lock) | no: the compare-and-set stays inside; no default for `registry` or effects | one lock instead of a coordinator field: same acquisition points, one owner; **must be verified in the diff that all three call sites use the same instance** | no: production passes real effects, tests pass recorders | it makes the race testable; it does not mask it | better: lock, write and effect order in one 20-line unit |
| `TrustTransactions.forget` | no | no | same lock | no | no | yes |
| `TrustTransactions.confirmSession` | no; lambdas keep the reads inside the lock and the short-circuit order | no: `ownsDeviceId`, evaluate and remember stay inside the lock | none | no | it does **not** cover the window between the lock release and `markConnected` (4421); see 7 | yes |
| `QrPhoneFinish` (phase 2) | no, if the lambdas are executed in today's order | no | none | lambdas capture socket and state; a test cannot prove the capture is right | no | medium: the lambdas are the risk |
| `QrCompletion.commitPin` | no | no: `responder.pinWritten` stays the gate; the failure branch stays in the coordinator | none (main queue) | `registry` is injectable already; production passes the real one | no | yes |
| `QrRevocation.forget` | no | no | none | no | no | yes |
| `QrSessionRules.acceptsMessage` | no | no | none | no | no | trivial |
| test-support moves | n/a | n/a | n/a | tests only | n/a | n/a |

Cross-cutting rules (PROPOSED, to be enforced in review):

- **No default arguments for `registry`, the lock or any trust effect** in any unit.
- **`internal` visibility** only; no `@VisibleForTesting` public; no reflection; no global state.
- **The coordinator may not keep a second copy** of the moved statements.
- **Diff discipline**: the production diff may contain only moved lines, the new call sites, the new file and the
  deleted `trustLock`. Anything else is a defect in this task.
- **Security reviewer** (CLAUDE.md): the diff touches pin writes and revocation, so the review is proposed to
  the owner, who starts it.

## 7. Findings and gaps this design cannot close

| Item | Detail | Label |
|---|---|---|
| **Window after the guard (Android)** | `completeIfConfirmed` releases `trustLock` after the guard (4406) and then calls `peers.markConnected(current)` (4421, return value ignored), `registry.recordConnection` and `peerLifecycle.sessionStarted` (4437). A `forget` between the two removes the session via `endSession`; `markConnected` then returns `false` and the code continues. The lifecycle event may then fire for a session that was just removed. The lock does not cover this window | INFERRED from the code read; not demonstrated. `confirmSession` leaves it as is (a move, not a fix); a separate decision |
| **Late non-QR message after Forget** | Android: the gating of message kinds on a removed session was not read. macOS: `receiveQr` has the guard; other kinds were not read | UNKNOWN |
| **Wiring** | The coordinator's calls into the new units are verified only by diff review, compilation and the hardware checklist | by design |
| **Handover failure on macOS** | the steps after `commitPin` (identify, completion) stay untested | by design |
| **A duplicate `commitPin` on macOS writes the registry before the responder check** | unreachable (INFERRED); documented by the scenario 8 test | existing behaviour, not changed |

## 8. Implementation order (PROPOSED; each step ends green before the next)

Baselines to preserve: Android 72 and macOS 110 in the M2.1 class sets. Run the focused class set after each
step; run the full platform suites at the end of each platform block and once more at the end.

1. **Android test support** (tests only): share `FlakyPreferences` with an `onCommit` hook. Rerun: 72/72.
2. **Android: add `TrustTransactions` and its tests together**, unwired. Tests first (red), then the class
   (green). Scenarios 1 to 4, 7, 7b, 8, 9.
3. **Android: wire the coordinator** (three call sites, delete `trustLock`, add `trust`). The diff must show
   only those lines. Compile; rerun the Android set (72 + new); full Android suite.
4. **macOS test support** (tests only): move the `Phone` helper and its helpers. Rerun: 110/110.
5. **macOS: add `QrPairingCompletion.swift` and `QrPairingCompletionTests` together**, unwired. Scenarios 1 to
   3, 5, 6, 8, 9.
6. **macOS: wire the coordinator** (`completeQrPairing`, `forget(deviceID:)`, `receiveQr` guard). Compile;
   rerun the Mac set (110 + new); full `swift test`.
7. **Optional phase 2 (Android)**: `QrPhoneFinish` and scenario 5, only if the owner approves.
8. **Review**: line-by-line comparison of every moved block against the pre-change text; propose the security
   reviewer to the owner.
9. **Hardware checklist** (owner): new pairing; pairing with Forget on the Mac during the prompt; Forget on the
   phone during Finishing; repair with replacement; storage failure cannot be forced on hardware and stays
   covered by tests only.
10. **Report**: counts before and after, what is covered, and the residual list of section 7. No commit without
    the owner's say.

## 9. Acceptance criteria

1. **Behaviour**: the production diff consists only of moved statements, the new units, their call sites, the
   deletion of `trustLock`, and the `acceptsMessage` guard; reviewed line by line against the old text.
2. **Order and locks**: in the Android diff, `trust` is declared after `registry`; `trustLock` no longer appears
   (`rg trustLock` is empty); the three former users call the same `TrustTransactions` instance; the effects of
   `commitQrPin` run after the lock is released.
3. **Tests**: every scenario of 5.1 and 5.2 marked covered has a passing test that calls the production unit;
   scenario 4 (macOS), 5 (Android, without phase 2) and 6 (Android) are explicitly reported as not covered.
4. **Counts**: the M2.1 class sets still pass with at least the baseline counts (Android 72, macOS 110) plus the
   new tests; full platform suites pass; nothing skipped or silenced.
5. **No Keychain, no listener**: `rg "PairingCoordinator\(" macos/Tests` is empty;
   `rg "import Network|NWListener|NWConnection" macos/Sources/BridgeyMac/QrPairingCompletion.swift` is empty; new
   Mac tests construct `MacTrustRegistry` only with a unique test service name and a `persist` closure.
6. **No framework**: `android/app/build.gradle.kts` is unchanged; no `androidTest`.
7. **Visibility and defaults**: new types are `internal` (Kotlin) or module-internal (Swift); no default values for
   trust dependencies.
8. **Report**: states the residual (section 7) and that the wiring is verified by review and hardware only.

## 10. Open questions for the owner

1. **Approve the minimal scope**: `TrustTransactions` (Android) and `QrCompletion`, `QrRevocation`,
   `acceptsMessage` (macOS). Include or refuse the optional phase 2 `QrPhoneFinish`?
2. **Lock ownership**: accept that `trustLock` moves into `TrustTransactions` (one owner), rather than being
   passed in from the coordinator?
3. **Flags as lambdas** in `confirmSession`: accept the slightly heavier signature to keep the flag reads
   inside the lock?
4. **Test-support moves** (`FlakyPreferences`, the macOS `Phone` helper): acceptable as a first, test-only step?
5. **Security reviewer**: propose it on the production diff of steps 3 and 6 (your call to start it)?
6. **The window after the guard** (section 7): treat as a separate finding to analyse and decide later, not part
   of this task?
7. **Late-message gating** on Android (and non-QR kinds on macOS): authorise a read-only analysis before
   deciding whether any seam is needed for scenario 6?
8. **Hardware checklist** (step 9): who runs it and when, since the wiring depends on it?
9. **Naming**: `TrustTransactions`, `QrCompletion`, `QrRevocation` acceptable, or different names?

## 11. Confirmation

This was a design task only. No production code, test, configuration or existing document was changed; nothing
was built or run; no commit, stash, reset, checkout or branch change was made; all uncommitted changes are
preserved. The only new file is this report.
