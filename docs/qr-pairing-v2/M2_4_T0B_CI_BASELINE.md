# M2.4-T0b — CI baseline verification

Date: 2026-12-06. Diagnostic only. No code, CI configuration, commit, stash or branch change; nothing pushed; no
production build. HEAD `74550de`, branch `feature/multi-mac-attention`, 51 uncommitted status entries (preserved).
Labels: VERIFIED (read or run this session), INFERRED, UNKNOWN.

## 1. Recommendation

**CI baseline UNKNOWN — it cannot be verified reliably from here.** What is established: on this machine's toolchain the
macOS step of CI fails on a clean `HEAD` copy with the same four errors, so a failure in CI is possible but not
proven; the cause is in old code, not in M2.x. Details and the way to settle it are in sections 4 and 7.

## 2. What the CI workflow does (`.github/workflows/ci.yml`, VERIFIED)

| Question | Answer |
|---|---|
| Triggers | `push` to `main` and every `pull_request`. **No `workflow_dispatch`** |
| macOS job | `runs-on: macos-15`; `actions/checkout@v7`; step "Swift tests with warnings as errors" = `swift test -Xswiftc -warnings-as-errors`; then script validation, `./build-app.sh`, `ditto` |
| Toolchain / SDK | **not selected anywhere**: no `setup-xcode`, no `xcode-select`, no `DEVELOPER_DIR`, no version pin. It is whatever Xcode is the default of the `macos-15` runner image. That version is not in the repository: UNKNOWN. From general knowledge macos-15 images carry Xcode 16.x (Swift 6.0/6.1, macOS 15 SDK): INFERRED, not verified |
| `warnings-as-errors` | **yes**, `-Xswiftc -warnings-as-errors` |
| Complete macOS suite? | Yes: `swift test` at the repository root with no `--filter`, and the root `Package.swift` includes the feature test directories (`macos/Tests/BridgeyMacTests` plus `features/*/tests/macos`) (VERIFIED by the Package.swift header comment; the target list not re-read) |
| Android job | `ubuntu-latest`, JDK 17 (Temurin), `./gradlew :app:lintDebug :core:discovery:lintDebug :app:testDebugUnitTest :core:discovery:testDebugUnitTest :app:assembleDebug` (adds lint and assemble; test part equals what I ran locally) |
| Package | `swift-tools-version: 5.10`, Swift language mode 5 (compile line shows `-swift-version 5`) (VERIFIED) |
| Intent | the Package.swift header says the exclusions keep "the build warning-free": the project means to build clean under this flag |

## 3. Local environment (VERIFIED)

| Item | Local |
|---|---|
| Xcode | 27.2 (build 27B52), the only Xcode installed (`/Applications/Xcode.app`) |
| Swift | Apple Swift 6.4.2 (swift-driver 1.168.6); the Command Line Tools in `/Library/Developer/CommandLineTools` have the same 6.4.2 |
| SDK | macOS 27.2 (also 27, 26.5, 26 installed); deployment target 13.0 in the compile line |
| Build backend | the new build system (products under `.build/out/Intermediates.noindex`) |
| OS | Darwin 27.0 |
| Python/others | not relevant |

**Comparison:** local Swift 6.4.2 + SDK 27.2 against CI's default for `macos-15`, most likely an older Swift and SDK
(INFERRED). The warnings below concern Sendable/actor isolation, `weak` capture consistency and deprecated trailing
closure matching: classes of diagnostics that new compilers and SDKs add or tighten, so an older compiler on CI may
not emit them. That is a plausible explanation of a green CI, not a verified one. An older toolchain to reproduce CI
locally is not available (only 6.4.2 installed).

## 4. Can the existing workflow be run on a clean HEAD?

**No, not safely from here, and I did not.**
- The workflow starts only on a push to `main` or on a pull request. `HEAD` `74550de` is not on any remote branch
  (`git branch -r --contains 74550de` is empty), so there is nothing for CI to run. Running it needs a push and a pull
  request: a change in a shared environment and outside my instructions.
- The repository is private (unauthenticated GitHub API returns 404 for the Actions runs), `gh` is installed but not
  logged in, so I could not read the history of earlier CI runs either.
- The nearest pushed commit is `905c77e` (on `origin/feature/notification-domain`); whether a pull request exists for
  it and what CI said: UNKNOWN. The remote `main` is `b1621c5`; its CI result: UNKNOWN.

What would settle it (steps, not performed): the owner runs `! gh auth login` and then
`gh run list --workflow Build --limit 10` and `gh run view <id> --log` to see the macOS job of the latest run, **or**
pushes the branch and opens a draft pull request against `main` and reads the `macos` job: the step "Swift tests with
warnings as errors" and the Xcode/Swift version printed in the job's "Set up job" log. Reading the version from a
real log answers section 3 definitively.

## 5. Local result and classification (VERIFIED)

| Kind | What | Where |
|---|---|---|
| **Compile error under `-warnings-as-errors`** (not a test failure) | `Pairing.swift:8` missing `@preconcurrency` for `UserNotifications`; `Pairing.swift:791` and `:5432` `weak` capture of `self` differs from an implicitly captured strong reference; `NotchOverview.swift:945` deprecated backward-matching of an unlabeled trailing closure | old code |
| Warnings (become errors under the flag) | `Pairing.swift` 10 distinct lines (Sendable capture of `UNUserNotificationCenter` at 5424 and 5992; main-actor calls from `@Sendable` closures at 3074, 3079 `qrInvalidate`, 3617, 3624, 3625), `MediaRemoteView.swift`, `MediaRemoteController.swift`, `NotchIsland.swift` | old code |
| Test failure | **none**: without the flag `swift test` ran 1056 tests, 0 failures. With the flag no test ran (the build stopped) | |
| Environment difference | toolchain/SDK version (section 3); sandbox noise from CoreData/AddressBook XPC in the plain run is printed but is not a test failure | |

Reproduced on a clean `git archive HEAD` copy (`swift build --build-tests -Xswiftc -warnings-as-errors`): exit 1 with
the same four errors (`Pairing.swift:5425` there, 5432 locally because of the extra lines in the work tree), so the
problem exists at `74550de` without any uncommitted work.

## 6. Do the warnings concern the M2.x files and changes?

- **New or edited M2.x files: no warning from any of them (VERIFIED in the plain build).** The plain `swift test`
  (flag off) compiled the app target and the test target (it ran 1056 tests) and its log has no warning or error that
  names `QrPairingCompletion.swift`, `QrTestPhone.swift`, `QrPairingCompletionTests.swift` or
  `QrPairingResponderTests.swift`. A compiler that emits no warning without the flag emits none to turn into an error
  with it, so these files would not add an error (INFERRED, sound). The build with the flag never reached the test
  target, which is why this is shown through the plain build.
- **Changed lines of `Pairing.swift`:** the work tree differs from HEAD at five hunks (about lines 1024, 1031–1045,
  2933, 2985–3000, and the removed block after it). None of the ten distinct warning/error lines in `Pairing.swift`
  (8, 791, 3074, 3079, 3617, 3624, 3625, 5424, 5432, 5992) lies in them. Lines 3074 and 3079 (`qrInvalidate` from the
  sleep and lock observers) are QR-related code, but unchanged by M2.x; they come from the original observers and are
  on a clean HEAD too (VERIFIED by the HEAD-copy errors for the other lines; for 3074/3079 by the diff hunks: a
  warning only, not in the four errors).
- Android files are not part of this compile.

## 7. Conclusion

| | |
|---|---|
| What CI would do at `74550de` | UNKNOWN: depends on the Xcode/Swift of the `macos-15` image, which the repository does not pin |
| Likely if CI uses an older compiler | green, as the project intends (INFERRED) |
| Likely if CI's default Xcode is new enough | red for the same four errors, independent of M2.x |
| Effect of M2.x on CI | none found: no warning in any M2.x file or hunk |

**Recommendation: CI baseline UNKNOWN.** Continuing with T1 is reasonable because M2.x adds no diagnostic, but the
"full macOS suite as CI runs it" can only be claimed after the owner reads a real CI log (section 4). Until then the
honest macOS statement is: 1056 tests pass without the flag on Xcode 27.2; the flag build fails on old code on this
toolchain. Stopped here.

## 8. Owner decision (2026-12-06): left open, tracked

The owner will not settle this now (`gh auth login` did not complete in the session; the repository is private; a
push alone does not start CI). **The CI baseline stays UNKNOWN and is a known open item that must be verified before
any release or any claim that "CI is green".** It is tracked in the owner's backlog (outside git) as **REL-28**.
Work continues with T1 on the premise that M2.x adds no diagnostic of its own (section 6). The macOS statement in
every later report is: 1056 tests pass without `-warnings-as-errors` on Xcode 27.2; the build with the flag fails on
old code at `74550de` on this toolchain; the CI result is unverified.
