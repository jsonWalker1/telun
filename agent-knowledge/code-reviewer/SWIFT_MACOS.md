# Swift / macOS review notes (applied to Bridgey)

Bridgey facts verified 2026-11-01. External sources in `SOURCE_REGISTER.md`.

## Bridgey's macOS shape (verify before citing)
- SwiftUI app with AppKit where needed; `MenuBarExtra` (`.window` style) + Settings `Form`.
- `Pairing.swift` (>4,700 lines) holds sessions, handshake and much feature glue; most state is
  confined to the **main queue** (≈50 `DispatchQueue.main`/`@MainActor` uses on 2026-11-01).
  Network callbacks arrive on other queues and hop to main.
- **Swift 5 language mode** (`Package.swift`): no Swift 6 strict concurrency checking. Data races
  are not compiler-checked; review them by hand.
- Tests: `swift test` (XCTest), sources assembled by `Package.swift` from `macos/Tests` and
  `features/*/tests/macos` and domain test dirs (`diagnostics/tests`).

## Rules to check
| Rule | What to look for |
|---|---|
| State touched from Network/CoreBluetooth callbacks must hop to its owning queue/actor | Callbacks mutating `Pairing` state without `DispatchQueue.main.async` (C1) |
| Swift concurrency (EXTERNAL: TSPL Concurrency chapter): actor-isolated state is accessed only from its actor; `@MainActor` for UI state; `Sendable` for values crossing isolation | New `Task {}` or `async` code mixing with main-queue state without isolation |
| `DispatchWorkItem` / `Timer` lifetime | Timers not cancelled on session end, forget, sleep (C6); timers firing after the object they refer to is gone |
| Retain cycles in closures stored on long-lived objects | `[weak self]` missing in stored completion handlers, timers, NWConnection state handlers |
| `#if DEBUG` boundaries | Release build must compile and must not include debug-only features (C5). CI only builds debug; a release build is not proven by CI |
| Keychain writes return a status | Ignored `OSStatus`; rollback behaviour on failure (MacTrustRegistry checks and rolls back) |
| Sleep/wake | Sockets and timers across sleep; reconnect after wake; no assumption that wall-clock deltas are small |
| MenuBarExtra content lifetime | Work bound to panel visibility (telemetry) must stop when the panel closes |
| Main-thread blocking | Synchronous network, file or AppleScript work on main (media automation is serialized off the UI thread by design) |
