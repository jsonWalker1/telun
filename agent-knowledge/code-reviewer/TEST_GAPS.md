# Test gaps: how to review test coverage

## Where tests live (2026-11-01)
| Platform | Locations | Runner |
|---|---|---|
| macOS | `macos/Tests/BridgeyMacTests/`, `features/*/tests/macos/`, domain test dirs such as `diagnostics/tests/` (no `core/*/tests` exist on 2026-11-01) | `swift test` (Package.swift assembles sources) |
| Android | `android/app/src/test/java/dev/bridgey/android/`, `features/*/tests/android/`, domain `tests/android` dirs, `platform/android/*/src/test/` | `./gradlew :app:testDebugUnitTest` |
| Shared vectors | `protocol/test-vectors/crypto-v1.properties` | used by both suites |

There are no instrumented Android tests and no UI tests. Interop between the platforms is covered
only by shared vectors and hardware tests.

## Method
1. For each changed behaviour, Grep both test trees for the function/class name and for the message
   kind or constant. Name the test as `path::testName`. If you cannot find one, write `none`.
2. If a guard or rule exists on both platforms, check both suites (`ForgottenThereTest.kt` and
   `ForgottenThereTests.swift` are a pair).
3. For each Confirmed finding, describe the smallest failing test (inputs → expected result) and the
   level: unit, shared vector, or HW.
4. **Never name a test you have not found.** If the reviewer cannot Grep, say "not verified".

## Test-weakening patterns (T1–T5) — always report
| ID | Pattern |
|---|---|
| T1 | An assertion deleted or loosened in the same change that relaxes a guard |
| T2 | A test renamed so it no longer describes the guarantee it used to protect |
| T3 | An expected value changed to match new behaviour without a stated reason |
| T4 | A test moved to `@Ignore`/disabled, or skipped on one platform |
| T5 | A comment citing a finding ID (e.g. "F14:") removed from a test |

"Tests pass" after T1–T5 is not evidence of correctness.
