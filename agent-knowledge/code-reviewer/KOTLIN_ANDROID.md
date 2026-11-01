# Kotlin / Android review notes (applied to Bridgey)

Sources: Android coroutines best practices (updated 2026-09-24), coroutine testing guide
(2026-09-22), Doze, FGS types, edge-to-edge — see `SOURCE_REGISTER.md`. Bridgey facts verified 2026-11-01.

## Bridgey's Android shape (verify before citing)
- `PairingCoordinator.kt` is a large coordinator: socket read loops on IO threads, a coroutine
  `scope` on `Dispatchers.IO`, many `synchronized`/`@Volatile`/atomic uses (53 occurrences on
  2026-11-01). Mixed blocking I/O and coroutines → C1 risk is high.
- UI: one Compose `MainActivity.kt`; no ViewModel layer.
- FGS types declared: `connectedDevice`, `mediaProjection`, `dataSync`.

## Rules to check
| Rule (EXTERNAL source) | What to look for in Bridgey |
|---|---|
| Inject dispatchers; don't hardcode `Dispatchers.*` | Hardcoded dispatchers make code untestable with `runTest`; flag new hardcoding in logic that needs tests (Low unless it blocks a needed test) |
| Suspend functions are main-safe | Blocking socket/file/Keystore calls inside a `suspend fun` without `withContext(io)` |
| Avoid `GlobalScope`; scope owner defines lifetime | Coroutines launched in a scope that outlives the session they serve → work continues after disconnect (C6) |
| Make coroutines cancellable; don't swallow `CancellationException` | `catch (e: Exception)` around suspend calls in loops; loops without `ensureActive()` |
| Don't expose mutable types | Shared `MutableStateFlow`/mutable collections passed to other classes |
| Java memory model: a write on one thread is visible on another only through happens-before (volatile, lock, atomic, thread start/join) | Plain `var` flags shared between the read loop and coroutines (C1) |
| Doze: network suspended, alarms deferred, jobs/WorkManager don't run | Reconnect logic that assumes timers fire on time; tests that only pass awake |
| FGS: `dataSync` 6 h / 24 h limit; no `dataSync` start from `BOOT_COMPLETED` when targeting 15+ | New uses of `dataSync` for long-lived connectivity; boot-start paths |
| Edge-to-edge enforced at targetSdk 35+ | New screens that ignore insets (route to ux-designer if visual) |
| Runtime permissions in context, rationale, graceful degradation | New permission requests at startup; features that break instead of degrade |

## Bridgey-specific Android traps
- `SharedPreferences.apply()` is asynchronous and unchecked; trust writes using it can be lost on a
  crash (SECURITY_STATUS §B). Prefer `commit()` with a checked result for trust data.
- One UI (Samsung) background restrictions exceed AOSP; claims about background behaviour need HW evidence.
- Reinstalling the APK may disable the accessibility service (KVM): not a code defect, but a test trap.
