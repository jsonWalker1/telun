# Platform constraints

Checked 2026-11-01 from the build files and code, plus external sources from `SOURCE_REGISTER.md`.

## 1. macOS
| Fact | Value | Source |
|---|---|---|
| Minimum OS | macOS 15 (D-M1, 2026-12-13) | `Package.swift:64` |
| UI toolkit | SwiftUI with AppKit where needed | `BridgeyApp.swift:1–3` |
| Main surface | `MenuBarExtra` with `.menuBarExtraStyle(.window)` (a panel, not a menu) | `BridgeyApp.swift:45, 54` |
| Settings | One grouped SwiftUI `Form` (`.formStyle(.grouped)`), per-device `DisclosureGroup` | `BridgeyApp.swift:728–873` |
| Build | `swift test`; `macos/build-app.sh` → `.build/debug/Bridgey.app`; CI: `swift test -Xswiftc -warnings-as-errors` | `README.md`, `.github/workflows/ci.yml` |
| Debug-only code | `#if DEBUG` guards (BLE in debug builds); release build must compile without them | code |
| Distribution | Source build, signed with an Apple Development cert when available; no App Store | `README.md` |
| Localisation | `en.lproj`, `ru.lproj` | `macos/Resources/` |

Platform behaviour to account for (EXTERNAL / UNVERIFIED per change):
- Sleep, App Nap and display sleep suspend timers and sockets; wake re-creates network paths.
- `MenuBarExtra` window content exists only while shown; telemetry is subscribed only while the panel
  is visible (`BridgeyApp.swift:71`).
- macOS has no Dynamic Type; text styles have fixed sizes (HIG Typography). Body is 13 pt.
- Liquid Glass appearance exists in newer macOS releases; Bridgey targets 13+, so design must work on
  both pre- and post-Liquid Glass systems by using system materials and controls.

## 2. Android
| Fact | Value | Source |
|---|---|---|
| SDK | minSdk 31, targetSdk 36, compileSdk 36 | `android/app/build.gradle*:30–35` |
| UI toolkit | Jetpack Compose, Material 3 1.3.1 | build file `:89–91` |
| Theme | Custom fixed purple light/dark schemes; **no dynamic colour** | `MainActivity.kt:84–101, 438–439` |
| Foreground services | `connectedDevice`, `mediaProjection`, `dataSync` | `AndroidManifest.xml:152, 156, 226` |
| Localisation | `values/` (en), `values-ru/` | `res/` |
| Build/test | `./gradlew :app:lintDebug :app:testDebugUnitTest :app:assembleDebug` (CI) | `ci.yml:24` |

External constraints (EXTERNAL, Android docs, Apache 2.0):
- **Edge-to-edge is enforced** for apps targeting SDK 35+ on Android 15+; apps must handle system bar,
  cutout and gesture insets. Bridgey targets 36.
- `dataSync` foreground services are limited to **6 hours per 24 hours**; apps targeting Android 15+
  cannot start `dataSync`/`mediaPlayback` FGS from `BOOT_COMPLETED`. `connectedDevice` has no time
  limit but needs a qualifying runtime or manifest prerequisite.
- **Doze** suspends network access, defers alarms and jobs, ignores wake locks, with periodic
  maintenance windows. Test with `adb shell dumpsys deviceidle force-idle` / `unforce`.
- Runtime permissions: ask in context, show rationale when `shouldShowRequestPermissionRationale`,
  degrade gracefully, do not nag; repeated denial becomes permanent.
- OEMs (Samsung One UI) add their own background restrictions beyond AOSP.

## 3. Test hardware and environment
- Samsung Galaxy S23 Ultra (One UI) + MacBook Air; a second "work" Mac may run an older build.
- Maintainer observation (not in repo docs; UNVERIFIED in repo): the S23 runs a nightly Samsung mode
  roughly 01:00–07:20 that cuts TCP and BLE; overnight results in that window are not valid evidence.
- Maintainer observation: reinstalling the APK with `adb install -r` can silently drop Bridgey from
  enabled accessibility services, disabling KVM injection.
