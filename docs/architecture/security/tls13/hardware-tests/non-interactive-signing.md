# Hardware test procedure: non-interactive signing of the identity keys

Status: **procedure, partly executed (2026-12-10).** It exists because most operating-system states behind `IdentitySignOutcome` cannot be provoked safely or deterministically by
an automated test. Nothing in a JVM or a `swift test` run may be reported as the behaviour of Secure Enclave or Android Keystore unless the row below says it was observed.
Related: [interfaces.md](../interfaces.md) §3.1; code: `macos/Sources/TelunMac/IdentityKey.swift` (`IdentitySigningError`), `android/.../IdentityKey.kt` (`IdentitySigning`).

Rules for every run: use test keys or a test install, never the owner's real identity for destructive steps; record the device, the OS version, the exact error domain/code or exception class, and the elapsed time; a prompt appearing is itself a **failure** of the test.

## macOS (Secure Enclave)

| # | State | How | Expected outcome | Status |
|---|---|---|---|---|
| M1 | identity-policy key (`AfterFirstUnlock`, no user presence), non-interactive context | `swift test --filter MacIdentityNonInteractiveTests`; lab `~/projekty/telun/debug/cases/2026-12-nonint-sign/probe.swift` | signs, verifies | **observed** (Mac16,13, macOS 27.0.1, 2026-12-10) |
| M2 | key requiring user presence, non-interactive context | same test and lab | error `com.apple.LocalAuthentication -1004`, within a fraction of a second, no dialog → `userInteractionRequired` | **observed** (same Mac) |
| M3 | key with `WhenUnlocked`, **plain** signing while the Mac is locked | lab M8 (2026-12) | `NSOSStatus -25308 unable to sign digest` → `temporarilyUnavailable(keyStoreLocked)` | **observed** with the plain `sign`, i.e. **not** with the non-interactive context |
| M4 | the same as M3 **through the non-interactive path** (`SecureEnclaveIdentityKey.signNonInteractively`) | create a `WhenUnlocked` SE key in a lab script, lock the screen, wait 25 s, call the path, unlock | `-25308` or a LocalAuthentication error; **record which** | **observed** (Mac16,13, macOS 27.0.1, 2026-12-27, lab `debug/cases/2026-12-nonint-sign/probe-m4.swift`): while unlocked both paths signed; after the screen lock the non-interactive path returned `NSOSStatusErrorDomain -25308` in 0.00–0.01 s, identical to the plain path, no LocalAuthentication code, no prompt → the mapping `temporarilyUnavailable(keyStoreLocked)` holds. Not observed: signing again after unlock (the probe ended while still locked) |
| M5 | identity key signing right after boot, before the first unlock | reboot, run the lab binary over SSH before logging in | likely `-25308` → `temporarilyUnavailable`; **record** | **NOT RUN** |
| M6 | key reference refused by the Secure Enclave (`IdentityKeyError.enclaveRefused`) | cannot be provoked without corrupting a key | temporary | **not provokable**, policy only |
| M7 | identity survives an application restart with a hardware key | `testRealSecureEnclaveIdentityKeepsItsPublicKeyAcrossARestart` (in-memory Keychain, real Secure Enclave) and a manual run: note `identity.publicKey`, quit and start the app, compare | the same public key, no new Keychain item | automated part **observed**; the manual run with the real Keychain is **NOT RUN** |

## Android (Keystore / TEE) on the Samsung S23 Ultra

The production identity key has no authentication requirement, so most outcomes cannot occur today. Run with a **test install** (separate applicationId or a spike), never by editing the installed Telun's keys.

| # | State | How | Expected outcome | Status |
|---|---|---|---|---|
| A1 | production-policy key, `signNonInteractive` | a debug harness (a button or a `Log` line in a debug build of the spike) that calls `AndroidKeystoreIdentityKey.open(true)?.signNonInteractive(data)` and verifies with the public key | `Signed`, verifies, no UI | **NOT RUN** (no instrumented test infrastructure exists in the repository) |
| A2 | key with an authentication window, window expired | key-window spike `experiments/hw-key-auth-spike` (A5) | `UserNotAuthenticatedException` → `userInteractionRequired` | **observed** (Samsung S23 Ultra, API 37; `KEY_USE_LIMITATION_DESIGN.md` §12) |
| A3 | screen lock removed while an authentication-bound key exists | spike with an auth-bound key, then remove the lock | `KeyPermanentlyInvalidatedException` → `permanentFailure(keyInvalidated)` | **NOT RUN** (destructive for the test key; do it only on the spike's own key) |
| A4 | alias missing in the Keystore | spike or test install: delete the alias, call the harness | `NullPointerException` from the cast → `permanentFailure(keyMissing)` | **NOT RUN** |
| A5 | Keystore busy or a provider error | cannot be provoked deterministically | `temporarilyUnavailable(hardwareBusy)` | **not provokable**, policy only |
| A6 | identity survives an application restart | install, note `publicKey()`, force-stop and start, compare; then update the app (`adb install -r`) and compare | same public key, `created == false` | covered by `IdentityLifecycle` tests (JVM) for the decision logic; the Keystore part **NOT RUN** here |

## Reporting

Add each executed row to `experiments/tls-exporter-spike/RESULTS.md` or a dated section here with device, OS, observed error and elapsed time. A row stays **NOT RUN** until a real device or Mac produced the observation.


## Phase B device test (TLS adapter on a real phone)

Not an identity-signing test, but the same rule applies: a phone must produce the result. Command (phone connected over USB, unlocked, API 31 or later):
`JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home android/gradlew -p android :core:tls-transport:connectedDebugAndroidTest`.
It installs a test APK, so it adds an app to the phone. Expected: 8 tests (5 in `DeviceTlsTest`, 3 in `DeviceIdentityTest`; one may be skipped on a phone without a secure lock screen, and a skip is not a pass) (leaf key not Keystore-backed and no alias added or removed; TLS 1.3 with real Conscrypt and equal exporters; distinct exporter per connection; TLS 1.2 client refused; core authenticates over the adapter and an impostor is refused).
Record the phone model, API level and the result here. Status: **PASSED, Samsung SM-S918B / Android 17, 2026-12-10**.

Result 2026-12-10: **PASSED, 8/8, 0 skipped** on Samsung SM-S918B, Android 17 (API 37), security patch 2026-11-05, Wi-Fi ADB. Exit code 0; per-test list in `platform/android/tls-transport/build/outputs/androidTest-results/connected/debug/`. The test APK was uninstalled afterwards. (An earlier attempt the same day saw no device because the sandbox blocked LAN discovery.)
