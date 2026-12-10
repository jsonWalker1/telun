# M2.3a: QR Pairing coordinator test-seam analysis

Date: 2026-12-05. **Read-only analysis.** No source, test, configuration or existing document was changed;
nothing was built or run; nothing was committed; the branch (`feature/multi-mac-attention`, HEAD `74550de`)
and every uncommitted change are as they were. This report is the only new file.

Baseline this builds on: M2.1 (Android 63/63, macOS 101/101 PASS), M2.2 (Android 72/72, macOS 110/110 PASS;
18 negative unit tests added, production code unchanged).

## Labels

| Label | Meaning |
|---|---|
| VERIFIED | read in the named source or build file during this analysis |
| INFERRED | a conclusion drawn from verified facts; the reasoning is given |
| PROPOSED | a design suggestion, not decided, not implemented |
| UNKNOWN | cannot be established from the sources read |

Facts, inferences and proposals are kept in separate sentences and labelled. Nothing is assumed about
behaviour that the code does not show. Line numbers are from the working tree and can drift.

## 0. Summary

1. **Neither coordinator can be constructed in a unit test today.** Android: `PairingCoordinator` needs a
   `Context`, creates its own `SharedPreferences`-backed registry, a `Dispatchers.IO` scope and a
   `Socket`-bound `Session`, and the unit-test setup has no Robolectric, no mocking library and no
   `androidTest` source set. macOS: `PairingCoordinator.init` creates a registry over the real Keychain
   service, starts a real `NWListener` on port 42458, touches `UNUserNotificationCenter` and
   `UserDefaults.standard`, and `receiveQr` and `completeQrPairing` are private.
2. **What is testable already is the pure core**: both state machines, both registries (including failing
   persistence), `CompletionGate`, the admission and line-reader helpers, and the generic
   `PeerSessionManager<S>` (tested with fake sessions on both platforms).
3. **The trust-critical glue is small and local.** The decisions that matter (pin written before M6, no
   handover on a rejected write, other sessions ended in the same step as the pin, Forget wins over a
   finishing session, a replacement resets device state) occupy a few dozen lines in each coordinator.
4. **The smallest useful seam is not a testable coordinator.** It is two or three behaviour-preserving
   extractions of exactly those lines into small `internal` units that take their effects as parameters
   (PROPOSED, section 5). A full injectable coordinator is possible on macOS and much harder on Android and
   is not recommended as a first step.
5. **No seam tests the wiring.** Whatever is extracted gets real tests; the connection between the
   extracted unit and the coordinator stays covered only by hardware tests and review.

## 1. Android coordinator architecture

### 1.1 Structure (VERIFIED)

| Element | Where | Note |
|---|---|---|
| Class | `PairingCoordinator.kt:129`; constructor `(Context, localDeviceId, localDeviceName, port = 42458, BridgeySettings)` | one class of about 5,300 lines |
| Scope | `:137` `CoroutineScope(SupervisorJob() + Dispatchers.IO)` | real multi-threaded work; not injectable |
| Registry | `:586` `DeviceRegistry(AndroidTrustRegistry(context.applicationContext.getSharedPreferences("bridgey.trust", MODE_PRIVATE)))` | created inside the constructor; not injectable |
| Session manager | `:589` `PeerSessionManager<Session>(localDeviceId)` | generic; fine to test with fakes (`PeerDeliveryTest` does) |
| Session | `:5237` `private class Session(socket: Socket, outbox: SessionWriter)` | fields use `SystemClock.elapsedRealtime()` and `android.util.Log` |
| Locks | `:559` `trustLock`; `coreLock`; per-session monitor (`@Synchronized`, `synchronized(current)`) | |
| QR state | `:4435` `MutableStateFlow<QrPhoneState>` `qrState` | observable without any UI |
| Notifications | `:4445` a collector calls `QrPairingNotifications.update(appContext, state)` on every state | needs a `Context` |

### 1.2 The QR methods and what each depends on

| Method | Lines | Responsibility | External dependencies |
|---|---|---|---|
| `startQrScan` | 4457 | local action: identity check, mode, state `Scanning` | `identity`, `registry.device`, `diagnostics` |
| `onQrScanned` | 4479 | claim (CAS), parse, build the initiator, precheck, start the job | `QrPairingV1.scan`, `identity.sign`, `registry.pinnedMatchingUuid`, `scope.launch` |
| `runQrHandshake` | 4547 | the whole phone-side exchange: resolve, connect, M1, read loop, replace confirmation, pin write, M6, handover | `registry.presence()`, `connectWithTimeout` (real `Socket`), `SystemClock`, `scope`, `CompletableDeferred`, `handle(...)` |
| `writeQrPin` | 4678 | `registry.replacePin` under `trustLock`; end older sessions of that Mac; reset on replacement | `registry`, `peers`, `endSession`, `resetDeviceState`, `diagnostics` |
| `continueQrSession` | 4702 | install `session_id`/`session_key` into the session, `identify`, mark confirmed, 15 s watchdog | `peers`, `identify`, `completeIfConfirmed`, `scope.launch { delay }` |
| `completeIfConfirmed` | 4360 | under `trustLock`: the session still owns its deviceId and (for QR) the pin still evaluates as trusted; then `markConnected` | `registry.evaluate`, `peers`, many feature hooks |
| `forget` | 1308 | cancel a repair scan for the target; remove under `trustLock`; B-01 failure branch; reset; end the session | `registry`, `peers`, `resetDeviceState`, `cancelQr` |
| `handle` | 2868 | creates the `Session` from a socket, caps, `peers.addPending`, starts the read loop | `Socket`, `SessionWriter(scope)`, `SystemClock` |

Order inside `runQrHandshake`'s write branch (VERIFIED, lines 4616 to 4624): generation check, `writeQrPin`;
on failure `qrFail(SAVE_FAILED)` and return; then send M6, set state `Finishing`, then `handle(socket, ...,
qr = initiator.handOver())`. So the handover happens only after a successful pin write.

### 1.3 Dependencies that make a test hard (VERIFIED unless noted)

- **Android framework in constructors and field initialisers**: `Context`, `SharedPreferences`,
  `resources.configuration`, `FileOutbox(appContext)`, `QuickActions(appContext, ...)`, `SystemClock`,
  `android.util.Log` throughout.
- **Test environment**: `android/app/build.gradle.kts` lines 122 to 125 list only `junit:junit:4.13.2` and
  `org.json:json:20231013` as test dependencies; `unitTests.isReturnDefaultValues` is not set
  (`rg` found nothing); there is no `src/androidTest`. So android.jar stubs throw in unit tests and
  nothing replaces them. INFERRED consequence: constructing the coordinator, or even a `Session` (its
  initialisers call `SystemClock`), fails in a JVM unit test.
- **Network**: a real `java.net.Socket`. INFERRED: a loopback `ServerSocket` in a test could play the Mac,
  which would make an end-to-end test possible once the framework problem is solved.
- **Time**: `delay(...)` and `SystemClock.elapsedRealtime()`; the watchdogs run on the real clock.
- **Threads**: `Dispatchers.IO`; `trustLock` and `registry`'s `@Synchronized` serialise trust writes.
- **UI**: none needed (state flows), but the notification collector needs a `Context`.

### 1.4 What can already be replaced

`InMemoryPreferences` (and the new `FlakyPreferences`) replace the registry's storage; `PeerSessionManager<S>`
is generic; the initiator is a pure class. None of these can be *passed into* the coordinator, because it
builds its own registry, session manager and scope.

## 2. macOS coordinator architecture

### 2.1 Structure (VERIFIED)

| Element | Where | Note |
|---|---|---|
| Class | `Pairing.swift:282` `final class PairingCoordinator: ObservableObject`; `init(local: LocalDevice, settings: BridgeySettings)` at `:547` | |
| Registry | in `init`: `DeviceRegistry(trust: MacTrustRegistry())` | default service `dev.bridgey.mac.trust`: the **real** Keychain item; not injectable |
| Identity | `local.identity` (`MacIdentity`) | injectable: `MacIdentity(keychain:enclave:)` takes fakes; `LocalDevice` is a plain struct (`DeviceCore.swift:23`) |
| Session manager | `PeerSessionManager(localDeviceID:)` | generic; tested with `FakeSession` (`PeerDeliveryTests.swift`) |
| Session | `Pairing.swift:6033` `private final class Session`, wraps an `NWConnection` | `send` writes to the connection; the connection and the listener run on `.main` (`:3777`, `:3651`) |
| QR responder | `:2818` lazy, closures over `identity` and `registry` | already a pure state machine |
| QR state | `@Published qrPhase`; window controller `qrWindow` | observable without UI |

### 2.2 The QR methods

| Method | Lines | Responsibility | External dependencies |
|---|---|---|---|
| `startQrPairing` | 2868 | local action: invalidate old, mode, identity checks, `qrResponder.start` | `registry`, `identity`, `diagnostics` |
| `receiveQr` | 2920 | accepts M1 only on a fresh incoming session; routes later messages to the responder | `Session` (private), `QrSessionRules`, `peers.contains`, `diagnostics` |
| `performQr` | 2944 | executes the responder's reply: send, reject then close, or write | `Session.sendQr`, `endSession`, `completeQrPairing` |
| `completeQrPairing` | 2972 | `registry.replacePin`; `qrResponder.pinWritten`; end other sessions; reset on replacement; install the v1 key; `identify`; `completeIfConfirmed` | `registry`, `peers`, `endSession`, `resetDeviceState`, `bleCentral`, `Session` |
| `forget(deviceID:)` | 1024 | repair-offer end, B-02 failure branch, reset, end session | `registry`, `resetDeviceState`, `peers` |
| `qrPublish`, tick | 3016 | publishes the phase, schedules the responder tick | `DispatchQueue.main.asyncAfter` |
| `startQrObservers` | 3062 | sleep, screen sleep, screen lock | `NSWorkspace`, `DistributedNotificationCenter` |

### 2.3 Dependencies that make a test hard (VERIFIED)

- **`init` has side effects that a test must not trigger**: `startListener()` opens a real `NWListener` on
  42458 (`:3651`), `UNUserNotificationCenter.current()` is touched, `UserDefaults.standard` stores are
  created (`NotificationHistoryStore`, `DismissIntentStore`, outage store), `startBleTransportIfEnabled()`,
  `startDiagnosticObservers()`, `startQrObservers()`. The default `MacTrustRegistry()` would read and write
  the real trust Keychain item of the developer's Mac. INFERRED: a test that constructs the coordinator as it
  is would collide with a running app on port 42458 and could modify real pins.
- **Entry points are private**: `receiveQr`, `performQr`, `completeQrPairing` are `private`; the public
  entry points (`showQrPairingWindow`, `startQrPairing`, `forget`) create or touch UI and real services.
- **`Session` needs an `NWConnection`**. INFERRED: an unstarted `NWConnection` object can be created without
  network; its sends would be no-ops or errors. Not verified by running.
- **Concurrency is not an issue on macOS**: the listener, connections and QR timers run on `.main`
  (VERIFIED at the cited lines; the QR observers use `queue: .main`). INFERRED: coordinator operations
  are serialised by the main queue, so an interleaving is an ordering question, not a data race.

## 3. What can be tested today (no production change)

| Layer | Android | macOS | Level |
|---|---|---|---|
| Protocol core, strict decoding | `QrPairingV1Test` (15) | `QrPairingV1Tests` (16) | unit |
| Phone and Mac state machines | `QrPairingInitiatorTest` (21) | `QrPairingResponderTests` (35) | unit |
| Registry incl. failing persistence, Forget | `QrPairingPhase2Test`, `ForgetReliabilityTest` | `MacTrustRegistryTests` (11) | storage |
| `CompletionGate` | `IdentityTrustTest` | `IdentityTrustTests` | unit |
| Admission, line reader, copy | `QrPairingPhase2Test` | `QrPairingResponderTests`, `QrPairingCopyTests` | unit |
| `PeerSessionManager<S>` with fakes | `PeerDeliveryTest` | `PeerDeliveryTests`, `PeerDialsFallbackTests` | unit |

**A test that recreates the coordinator's sequence in test code and asserts it** (registry write, then end
sessions, then handover) is possible today but proves nothing about the production code: it tests a copy.
It is listed here only to be excluded (INFERRED, and a principle of the project's own procedure: tests
come from expected behaviour of the real code).

What is **not** possible without a change: anything that needs `onQrScanned`, `runQrHandshake`, `writeQrPin`,
`continueQrSession`, `completeIfConfirmed`, `forget`, `receiveQr`, `performQr`, `completeQrPairing` to run.

## 4. Scenario table

"Today" means testable now without changing production code. "Seam" refers to the proposals in section 5.

| # | Scenario | Android today | macOS today | What already exists | Minimal seam | Residual after the seam |
|---|---|---|---|---|---|---|
| 1 | **Forget during finishing** | **No.** The guard is in `completeIfConfirmed` (`4389` to `4398`) and `forget` (`1319`), both under `trustLock` (VERIFIED) | **Partly.** Forget before M6: `replacePin(expected: key)` fails (compare-and-set) so the responder ends `saveFailed`; both halves are tested separately (registry CAS, `pinWritten(.failed)`) | registry-level removal and CAS (both platforms); responder `deviceForgotten` (repair target) | Android: S3 (completion guard as a pure function) plus S1 (pin commit). macOS: S1 for the completion path | the call from `completeIfConfirmed` into the guard; the thread interleaving on Android |
| 2 | **Trust Registry rejects the pin write** | **No** for the coordinator branch (`qrFail(SAVE_FAILED)`, no M6). The registry returning `Failed` is tested | **Partly.** `pinWritten(.failed)` gives `ended(.saveFailed)` (tested); the coordinator's close reply is not | `aFailedCommitIsAFailedWrite`, `testAFailedPinWriteRollsBack`, `testASaveFailureEndsWithoutPairing` | Android: S1 and S2 (no M6, no handover after a failed write). macOS: S1 | wiring of the failure into the UI state |
| 3 | **Pin written, then finalisation fails** (no first message, Mac gone, 15 s watchdog) | **No.** Behaviour VERIFIED in code: the pin stays, state `DIDNT_FINISH` (`4721` to `4727`, `3042`) | **No** for the coordinator; the Mac writes its pin only after M6, then the phone failing leaves a pin on both | none | Android: S4 (finishing watchdog as an extracted, clock-injected unit) or S5 (framework). macOS: none minimal | a documented behaviour (B-03) cannot be asserted until a seam exists |
| 4 | **Handover only after a successful pairing** | **No.** Order VERIFIED (`4617` to `4624`) | **No.** Order VERIFIED (`completeQrPairing` returns before installing the key when `pinWritten` is false, `2975` to `2979`) | the derived `session_id` and `session_key` match on both sides (state-machine tests) | S2 (phone finish sequence) and S1 (Mac completion plan) | that the coordinator calls the extracted unit |
| 5 | **A late message arrives after Forget** | **No.** On a QR session a `qrpair.*` message on an ordinary session closes it (`3283` to `3290`); behaviour of other kinds after `endSession` was not read (UNKNOWN) | **Partly.** `receiveQr` returns early when `!peers.contains(current)` or `qrClosing` (VERIFIED, `2921`); the guard is private | `Session` closed state is a flag | S6 (a message gate taking `contains` and `closing` as inputs) or S5 | what the other message paths do on a removed session (UNKNOWN on both) |
| 6 | **Forget and pairing racing** | **No.** `trustLock` serialises them (VERIFIED), a stress test needs the extracted unit | **No race by construction** (everything on `.main`, INFERRED); the order is the question, covered by scenario 1 | registry `@Synchronized` is not stress-tested | S1 plus a two-thread test on the extracted unit | real thread timing on a device |
| 7 | **Repeated completion of the same pairing** | **Partly.** `onQrScanned` claims once (`qrScanClaimed.compareAndSet`, VERIFIED); a second M6 or `Done` after paired is covered at responder level on the Mac and by state at the initiator | **Yes at responder level** (M2.2: a late `.done` after PAIRED returns `.close(.failed)` and the phase stays `paired`; `pinWritten` after PAIRED is `false`) | `testARefreshAndAReplacementResultBothEndPaired…` | S1 to prove `completeQrPairing` runs once per `.write` | none significant |
| 8 | **Replacement resets device state in the same step as the pin** | **No** | **No** | the registry replaces and drops metadata (tested); the reset is the coordinator's | S1 | wiring |
| 9 | **Older sessions of the device end with the pin write** | **No** | **No** | `PeerSessionManager` removal is tested in isolation | S1 | wiring |

Rows 1 to 7 are the scenarios required by the task; rows 8 and 9 are added because they are the other
two trust-critical effects in the same lines of code.

## 5. Proposed minimal test seam

Everything in this section is PROPOSED. Nothing is implemented. Each proposal moves existing lines
without changing their order or the locks around them, and exposes them as an `internal` unit that takes
its effects as parameters.

### S1: the pin commit unit (both platforms)

**Android.** Extract the body of `writeQrPin` (lines 4678 to 4695) into
`internal class QrPinCommit(registry: DeviceRegistry, trustLock: Any, endSessionsOf: (String) -> Unit,
resetDeviceState: (String) -> Unit)` with `fun write(write: QrPhonePinWrite): PinWriteResult` that does exactly:
`synchronized(trustLock) { registry.replacePin(...) }`; on `Failed` return without any effect; otherwise end
the sessions of that Mac; reset on `Replaced`. The coordinator keeps the diagnostics line and the
`Boolean` conversion. Lock and call order stay as they are today.

**macOS.** `completeQrPairing` does more (installing the v1 key, `identify`, `bleCentral`). The smallest cut
is to separate the **trust step** (lines 2973 to 2996: `replacePin`, `pinWritten`, end other sessions, reset on
`replaced`, refresh the trusted set) into a unit that takes `registry`, the responder callback and effect
closures, and leaves the **session handover** (lines 2998 to 3013) in the coordinator.

*What it enables*: scenarios 2, 8, 9 fully at the unit level; 1, 6 and 7 for the trust step, including a
two-thread test on Android; 4 for "no handover after a failed write" if the failure is the unit's return value.

### S2: the phone finish sequence (Android)

Extract the ordering in the write branch of `runQrHandshake` (`4616` to `4624`) as a small function that takes
`writePin: () -> Boolean`, `sendM6: () -> Unit`, `startSession: () -> Unit` and returns whether it
completed: pin write, then M6, then handover, and none of the latter two after a failed write.

*What it enables*: scenario 4 and the "no M6 without a pin" rule (P1-4 of the audit).

### S3: the completion guard (Android)

Express the predicate of `completeIfConfirmed` (`4389` to `4392`) as a pure function of three inputs: the session
still owns its deviceId, the session is QR-paired or confirmed as paired, and the registry's evaluation of the
presented key. The `synchronized(trustLock)` block and the `registry.remember` side effect stay in the
coordinator.

*What it enables*: scenario 1 (a Forget during finishing makes the guard false) as a table test over the
inputs. It cannot prove that the coordinator takes the lock.

### S4: the finishing watchdog (Android, optional)

Make `QR_FINISHING_MILLIS` and the check `peers.phase(current) != CONNECTED` a unit with an injected
scheduler and clock. Only needed for scenario 3.

### S6: the message gate (macOS, optional)

Move the first line of `receiveQr` (`!current.qrClosing, peers.contains(current)`) into a pure function.
Only needed for scenario 5; the benefit is small.

### Rejected or deferred options

| Option | Why not first |
|---|---|
| **S5a: injectable coordinator, macOS** (a second `init(local:settings:registry:services:)` with services off) | needs about six injection points (registry, `UNUserNotificationCenter`, listener, BLE, diagnostics observers, `UserDefaults` stores); a second construction path can drift from the real one; large diff in the most security-sensitive file |
| **S5b: Robolectric or an `androidTest` source set, Android** | new test infrastructure and dependency; the coordinator still needs a deterministic scope and clock, and a loopback "Mac"; the only route to true end-to-end coordinator tests on Android; an owner decision |
| **S5c: `isReturnDefaultValues = true`** | silences "not mocked" errors globally, hides framework use in code under test, and still gives no `Context` |
| **S7: extract a whole `QrPairingFlow` class owning all QR glue on each platform** | the most complete, the largest production change; a candidate for a later phase after S1 to S3 prove the approach |
| **Tests that re-implement the sequence in the test** | proves nothing about production code (section 3) |

## 6. Risks of the proposed seam

| Risk | Detail | Mitigation (PROPOSED) |
|---|---|---|
| **Reordering** | moving lines into a unit can change the order of the registry write, the session endings and the reset | extract by copy, keep the statements in the same order and inside the same `synchronized` block; review the diff line by line |
| **Lock scope change** | on Android the pin write and the guard must stay under the same `trustLock` the Forget path uses | the unit takes `trustLock` as a constructor argument and the coordinator passes its own; add a test that the lambdas run while the lock is held |
| **Weakened checks via defaults** | a seam with default arguments could let a caller skip the compare-and-set or the guard | no default values for the trust dependencies; `internal` visibility only |
| **Shadow implementation** | a test that rebuilds the sequence instead of calling the extracted unit | tests call only the production unit; the coordinator calls the same unit |
| **False confidence** | a green unit test does not prove the wiring | keep the hardware checklist as the gate for wiring; name the residual in every report |
| **Logging and diagnostics order** | moved lines carry `diagnostics.record` and `Log` calls | leave logging in the coordinator, outside the unit |
| **Visibility** | `private` to `internal` widens the surface within the module | `internal`, no `@VisibleForTesting` public; no reflection |
| **Nondeterminism** | thread tests on Android can be flaky | bounded iterations with a barrier; assert invariants (pin state, effect counts), not timing |
| **Review burden** | the change touches pairing and trust | per `CLAUDE.md`, propose the security reviewer on the diff; the owner starts it |
| **Scope creep** | the extraction invites cleanup | the diff may only move lines and add parameters |

## 7. Recommended order of implementation (PROPOSED)

1. **Decide the level** (open question 1). Everything below assumes S1 to S3 are accepted.
2. **S1 on Android** (smallest, highest value, pure Kotlin): extract `QrPinCommit`, wire the coordinator,
   add tests for scenarios 2, 8, 9, then the two-thread Forget race (6). Rerun the M2.1 class set; expect no
   count drop.
3. **S3 on Android**: the completion guard, with the table test for scenario 1.
4. **S2 on Android**: the finish sequence, for scenario 4.
5. **S1 on macOS**: the trust step of `completeQrPairing`, with the same scenarios.
6. **Re-measure**: update the coverage audit's coordinator section; keep the hardware checklist.
7. **Only then** consider S4, S6, or the larger S7 or S5b if the remaining gap (scenario 3, scenario 5) justifies it.
8. After every step: relevant tests, then the platform suites, per the engineering procedure; no commit
   without the owner's say.

## 8. Open questions for the owner

1. **Level of intervention.** Accept the small behaviour-preserving extractions S1 to S3 (recommended), or
   require no production change (then only the hardware tests remain for these paths), or invest in a
   framework route (S5b) or a larger refactor (S7)?
2. **Android test infrastructure.** Is adding Robolectric (or an `androidTest` source set) acceptable?
   That is the only way to run `onQrScanned` and `runQrHandshake` as they are.
3. **Mac construction.** If a full-coordinator test is wanted later, may `PairingCoordinator.init` get a
   second, test-only entry (injected registry, no listener, no notifications)?
4. **Review.** Should the security reviewer be proposed for the extraction diff (the lines concern pin writes
   and revocation)? CLAUDE.md says the owner starts it.
5. **Documenting B-03.** Should the "pin stays after a failed finalisation" behaviour be asserted by a test
   (needs S4) or only documented?
6. **Android concurrency tests.** Acceptable to add a bounded multi-thread stress test (two threads, barrier,
   N iterations) for Forget versus pairing, given the flakiness risk?
7. **Unread paths.** The behaviour of non-QR message kinds on a removed session (scenario 5) was not read on
   either platform; should it be analysed before choosing S6?
8. **Scope of the next task.** Which of S1, S2, S3 does the owner authorise as M2.3b?

## 9. Confirmation

This was a read-only analysis. No source, test, configuration, build file or existing document was changed;
nothing was built or run; no commit, stash, reset, checkout or branch change was made; the existing
uncommitted changes are untouched. The only new file is this report.
