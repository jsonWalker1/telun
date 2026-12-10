# Secret lifetime in memory and Keychain access to the identity item

Date: 2026-12-07. Read only: source reading, one `security dump-keychain -a` (attributes and access list, **no secret data**, no `-d`), one `codesign -dv`. No source, test, config or build change, no key/Keychain/Keystore modification, no commit. Labels: VERIFIED IN SOURCE / VERIFIED ON DEVICE / DOCUMENTED PLATFORM CAPABILITY / INFERENCE / UNKNOWN.

## 1. Summary
- **No explicit wiping anywhere.** A search for `fill(0`, `Arrays.fill`, `resetBytes`, `memset_s`, `zeroize`, `wipe` finds nothing in the macOS sources or the Android app (the only Android `wipe`-like hits are unrelated UI text). Secrets are plain `Data`/`ByteArray`/`SymmetricKey` values freed by ARC/GC: their bytes can stay in memory after use until overwritten (INFERENCE from the language runtimes; not measured).
- Identity key: not in process memory (section 4 of the main audit). The values that **are** in memory are short lived and software only (section 2).
- Mac Keychain: the identity item is readable without a prompt only by apps matching the signing requirement in its ACL; **other apps of the same user are not on the list** (section 3). The enclave key itself is not bound to the app: whoever obtains the stored reference can ask this Mac's Secure Enclave to sign (INFERENCE, section 3.3).

## 2. What lives in memory, how long (VERIFIED IN SOURCE unless noted)
| Value | Where | Lifetime | Wiped? |
|---|---|---|---|
| QR pairing secret (32 random bytes, in the QR URI) | Mac: `QrPairingResponder.swift:211-216`, `Offer.early`; Android: `QrPairingInitiator.kt:95` `EarlySecret(payload.secret)` | Mac offer lifetime 120 s (`offerLifetime`, :144), ends on expiry, use, cancel, sleep/lock (`qrInvalidate`); Android for the pairing run | no explicit wipe |
| Also visible outside memory | the QR is **drawn on the Mac screen** for up to 120 s and read by the phone camera | screen capture, shoulder surfing, screen sharing during that window (INFERENCE) | n/a |
| Ephemeral ECDH private keys (handshake) | `QrPairingV1.swift:281` (`shared` -> `z`), Android `QrPairingInitiator.kt:153` | one handshake | no explicit wipe |
| Derived session/traffic keys | Mac `RecordLayerV2.swift:168-226` (`SymmetricKey`, `let key`); Android `RecordLayerV2.kt:109-124` (`RecordDirectionKeys`, `RecordKeySchedule.secret`) | per session/channel instance | no explicit wipe |
| Identity private key | not here: Secure Enclave / TEE; app holds a reference | n/a | n/a |
| Pins, public keys | memory and persisted (trust registry) | not secret | n/a |

Effects (INFERENCE): a memory dump or debugger on a compromised device during or shortly after a session can yield that session's keys and, during the 120 s window, the QR secret. It cannot yield the identity private key. Leftover bytes after a session ending is a hardening gap, not a finding against the protocol; Swift `SymmetricKey` is documented to zero on deinit, Data/ByteArray are not (DOCUMENTED PLATFORM CAPABILITY, not re-verified).
- Persistence: no session key or QR secret is written by the code paths read here (only the trust pins and the identity item; trust Keychain accessibility is `AfterFirstUnlockThisDeviceOnly`, MacTrustRegistry.swift:208). A full search for persisted secrets was not done: UNKNOWN beyond the greps above.
- Logs: log hygiene is covered by the source-scan tests `QrLogHygiene*` (QR payload, secrets, keys are not logged). Not re-run here.

## 3. macOS: who can use the identity item
### 3.1 Item and ACL (VERIFIED ON DEVICE, `security dump-keychain -a`, login keychain)
- Item: generic password, service `dev.bridgey.identity`, legacy file-based login keychain (no `kSecUseDataProtectionKeychain`; `Pairing.swift:6574` sets only `AfterFirstUnlockThisDeviceOnly`, no `kSecAttrAccessGroup`, no custom `SecAccess`).
- Entry 0 (decrypt/derive/export_clear/export_wrapped/mac/sign, don't-require-password): trusted application list has **one** entry with requirement `identifier "dev.bridgey.mac" and anchor apple generic and certificate leaf[subject.CN] = "Apple Development: <owner> (...)"` (the path recorded is the old `/Applications/Bridgey.app`; the tool printed status -67068 for that path; the meaning of that status was not looked up. The requirement is identity based, not path based, so the renamed `Telun.app` with the same bundle id and certificate satisfies it: INFERENCE).
- Entry 3: partition list `teamid:YLZAY7AFSU`: only code signed by this developer team (or Apple, by the usual rule) may use the item without a prompt (DOCUMENTED PLATFORM CAPABILITY).
- Entry 4: `change_acl` has an empty application list, so changing the ACL needs the user's login keychain password/prompt.
- Reading the ACL did not touch the secret value.

### 3.2 What that means (INFERENCE from 3.1)
- A different app of the same user is not in the ACL, so reading the item triggers a keychain prompt (or fails in a non-interactive context). The user clicking "Always allow" would add it.
- **CORRECTION (2026-12-08, M10 in `MAC_KEY_AUTH_LAB_PROTOCOL.md`):** the original text here said that any code signed by the same Apple Development certificate matches the ACL requirement. The ACL requirement also names the identifier `dev.bridgey.mac`; in the lab a same-team app with a **different identifier was blocked by a dialog** (OBSERVED, n = 1). Code that carries the same identifier and the same certificate would match (INFERRED from the requirement, not tested). Original statement, now superseded: Any code that is signed by the same Apple Development certificate/team YLZAY7AFSU matches the ACL requirement without a prompt. Your own other builds or tools signed with that certificate are therefore trusted by the item. Not a defect, but it is the trust boundary: the signing certificate.
- **Debuggers/injection:** `codesign` shows the hardened runtime flag on `/Applications/Telun.app` (flags=0x10000 runtime), which blocks attaching and library injection unless an entitlement allows it. Entitlements were not dumped, so `get-task-allow`/library-validation exceptions: UNKNOWN. A debug build signed with `get-task-allow` would weaken this.
- **Root:** a root process can read the login keychain files but they are encrypted with the user's keychain key; with the user logged in it can request access paths a normal app cannot. Not measured: UNKNOWN.

### 3.3 The enclave key is not bound to the app (INFERENCE, DOCUMENTED PLATFORM CAPABILITY)
The stored value is CryptoKit's `dataRepresentation` (IdentityKey.swift:54-59, :105). Per CryptoKit's design, any process holding that blob on the same Mac can load it into the Secure Enclave and sign with it; the key has only `.privateKeyUsage`, no biometric or password (IdentityKey.swift:77). So the protection against use is **the Keychain item's ACL (3.1)** plus the OS isolation of the app, not the enclave binding to the app. The blob is useless on any other Mac (checksum check at IdentityKey.swift:93 only guards corruption). Not tested on the device (would need a second differently signed process reading the item: not done).

## 4. Android
- `allowBackup="false"` (AndroidManifest.xml:93): app data and prefs are not in cloud/ADB backup (VERIFIED IN SOURCE). Keystore keys do not enter backups anyway (DOCUMENTED PLATFORM CAPABILITY).
- Keystore key use is limited to the app's UID by the platform; another app cannot use alias `bridgey.identity.p256.v1` (DOCUMENTED PLATFORM CAPABILITY). Root or a compromised OS can ask for signatures (main audit, section 12.2).
- Whether the release build is non-debuggable: the manifest has no `android:debuggable`; the Gradle build type was not read (UNKNOWN). A debuggable build allows `run-as` into the app's memory and files on an unrooted device.
- Session keys in `RecordKeySchedule`/`RecordDirectionKeys` are plain `ByteArray`s (RecordLayerV2.kt:109-124): same remarks as section 2.

## 5. Risks (ranked, none verified as exploitable here)
1. Session/QR secrets are not wiped; leftover bytes in memory dumps (hardening, low to medium on a compromised device only).
2. Enclave key use is guarded by the Keychain ACL and the signing certificate, not by the enclave itself; build/signing hygiene is the boundary (medium, depends on entitlements, UNKNOWN part).
3. QR secret visible on screen for 120 s (low; by design of QR pairing).
4. Debug/entitlement exceptions on either platform could weaken process isolation (UNKNOWN).

## 6. What would settle the UNKNOWNs (not done)
- `codesign -d --entitlements - /Applications/Telun.app` (read only) for `get-task-allow` and library validation; Android `build.gradle` build types for `debuggable`.
- Memory test of leftover secrets: only on a test device/build; needs a debugger; not read-only, so not done.
- A second signed process reading the Mac item to see the prompt: changes Keychain access state if "Always allow" is clicked; not done.
- Any change (wiping with `resetBytes`/`Arrays.fill`, binding the key with a stricter ACL or `.userPresence`) is a code change and needs the owner's approval and a design first.

## 7. Follow-up readings (2026-12-07), closing UNKNOWNs of sections 3.2, 4, 6 (read only)

### 7.1 macOS entitlements of the installed app (VERIFIED ON DEVICE, `codesign -d --entitlements -`)
- `/Applications/Telun.app`: identifier `dev.bridgey.mac`, team `YLZAY7AFSU`, Apple Development signature, hardened runtime (`flags=0x10000`).
- Entitlements: only `com.apple.security.automation.apple-events` and `com.apple.security.device.audio-input`. **No `get-task-allow`, no `disable-library-validation`, no JIT/dyld exceptions.** So the installed build is not debugger-attachable and does not allow unsigned library injection (DOCUMENTED PLATFORM CAPABILITY of the hardened runtime). Section 3.2's UNKNOWN is closed for this build.
- The SwiftPM debug build products (`macos/.build/...Entitlements.plist`) **do** carry `get-task-allow`: debug/test builds are attachable. Relevant only if one of those is signed with the same certificate and run (they then match the Keychain ACL, section 3.1). VERIFIED IN SOURCE (build artefacts), not run.

### 7.2 Android build type (VERIFIED ON DEVICE / IN SOURCE)
- `build.gradle.kts:60-69`: `release` does not set `debuggable` (platform default is false) and is minified; `debug` is the default debuggable type.
- **The build installed on the owner's phone is DEBUGGABLE:** `dumpsys package dev.bridgey.android` shows `pkgFlags=[ DEBUGGABLE HAS_CODE ALLOW_CLEAR_USER_DATA ]`, `versionName=0.6.0-rc.3+g32ca147`.
- Consequence (INFERENCE from the platform): anyone with the phone unlocked and USB debugging authorised (or a PC the phone trusts) can `adb shell run-as dev.bridgey.android` into the app's private files and attach a debugger, i.e. read prefs (pins, not secrets) and process memory (session keys, 7.2 of section 2) and make the app sign. The identity key itself still cannot be exported (hardware), but use is possible through the app. This is a property of the test build, not of a release build. Whether a release build is non-debuggable is only shown by its manifest/package flags after building: not checked (no build allowed).
- Note: no release APK was inspected.

### 7.3 Proposed changes (design only, nothing implemented; each needs owner approval and a security review)
| # | Change | Effect | Cost/risk |
|---|---|---|---|
| C1 | After use, overwrite session/handshake secrets (`ByteArray.fill(0)` on Android, a zeroising wrapper or `resetBytes` for `Data` on macOS) in `RecordKeySchedule`, `RecordDirectionKeys`, QR `EarlySecret` and handshake outputs | shrinks the window for leftover secrets in memory dumps | JVM/ARC may have made copies (strings, `Data` copies), so only partial; touches crypto code: tests (U1 vector replay) must still pass |
| C2 | Add `securityLevel`/`protection` to the diagnostics export | closes the one missing direct evidence (main audit, section 9) | tiny, no crypto change |
| C3 | Release gate: a check that the release APK is not debuggable and the macOS release is not signed with `get-task-allow` | keeps the debuggable test build from being mistaken for a release | CI/build script change |
| C4 | Optional later: bind the Mac enclave key to the user (`.userPresence`) or to a stricter ACL; Android `setUserAuthenticationRequired` | key use needs the user | **breaks background reconnect** (IdentityKey.swift:73-74), product decision; belongs to the TLS key decision (SP-03) |
| C5 | Shorten QR exposure (e.g. shorter offer lifetime or an on-screen hint) | less time for screen capture | UX/product decision |
Recommended order: C2, C3, C1; C4 and C5 with SP-03 and a UX review.
