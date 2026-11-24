# Test estate (2026-11-01, counts updated 2026-11-23)

## Suites
| Location | Files (approx.) | Runner |
|---|---|---|
| `macos/Tests/BridgeyMacTests/` | 31 | `swift test` |
| `android/app/src/test/java/dev/bridgey/android/` | 34 | `./gradlew :app:testDebugUnitTest` |
| `features/*/tests/{android,macos}/` | calls 5, clipboard 4, files 3, find 2, handoff 5, media 8, notifications 8, photos 1, ping 2, screen-share 2, telemetry 11 | both runners (wired by `Package.swift` and the Gradle source sets) |
| `diagnostics/tests/` | 18 | both runners |
| `platform/android/*/src/test/` | 2 | Gradle |
| `experiments/ble-transport-poc/` | 5 | debug-only source sets |
| `protocol/test-vectors/crypto-v1.properties` | shared | both suites must match |

Counts by file name (`*Test.kt`, `*Tests.swift`); test counts per file not computed. 2026-11-23:
`macos/Tests/BridgeyMacTests/` 50 files, Android `app/src/test` 51 files, `features/*/tests` 59 files;
Mac 942 tests green, Android all green (b1621c5).

Paired suites exist for cross-platform rules, e.g. `HandshakeGateTest.kt` ↔ `HandshakeGateTests.swift`.
When a rule exists on both platforms, a scenario must name both tests.

## CI (`.github/workflows/`)
- `ci.yml`: Android lint + unit tests + debug build; Swift tests with warnings as errors; script and
  metadata validation; macOS debug app build.
- `security.yml`: CodeQL `security-extended` (Kotlin/Java, Swift) with a SARIF gate (High/Critical fail).
- `release.yml`, `verify-android-release.yml`, `pages.yml`.
- **Not covered by CI:** a macOS release build (`#if DEBUG` reachability), HW behaviour, interop.

## Commands (main session runs them)
```sh
swift test                                 # repo root, macOS
cd android && ./gradlew :app:testDebugUnitTest :app:assembleDebug   # needs a JDK (Android Studio JBR)
swift build -c release                     # release-configuration compile check (not in CI)
```

## Release acceptance
`docs/testing-0.6.md`: green Build/Security, no unresolved high-severity findings, device/OEM acceptance
recorded separately.
