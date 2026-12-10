# Telun — hardware-backed identity key audit (macOS Secure Enclave, Android Keystore)

Date: 2026-12-06. Read-only investigation. HEAD `74550de`, branch `feature/multi-mac-attention`. No source, test,
configuration or build file was changed; nothing was built; no key was created, deleted, rotated or regenerated;
no Keychain or Keystore state was modified; no key material was read or exported. **One action on a device, done with the
owner's explicit permission:** the Android app was force-stopped and relaunched once to make it log its identity level
(section 4.3), and the Mac app Telun was quit and relaunched once to capture its identity load (section 3.5); neither touches
the key stores. The working tree is unchanged by this task (64 status entries, the same as
before); this file is the only new file.
This document is about the **identity keys** (the long-term P-256 keys that peers pin). It is not about Forget:
the phone currently runs a build from the separate Durable Forget branch (section 3.4) and this audit does not compare
Forget implementations.

Evidence categories (every row below carries one):
**SOURCE** = VERIFIED IN SOURCE (read in this repository this session) · **DEVICE** = VERIFIED ON DEVICE (a read-only
query on the real device this session) · **DOC** = DOCUMENTED PLATFORM CAPABILITY (vendor documentation or AOSP, not
re-read line by line unless stated) · **INFER** = INFERENCE (follows from the above, not directly observed) ·
**UNKNOWN**.

## 1. Executive summary

- **macOS (this MacBook, model `Mac16,13`, macOS 27.0.1).** The Keychain holds exactly one identity item, in the
  Secure Enclave store `dev.bridgey.identity` / `p256-secure-enclave-v1` (created 2026-11-08 16:33:26Z, never modified).
  The legacy software store `p256-signing-v1` is **absent** (DEVICE, attributes only). In the source, that store is written
  only for a Secure Enclave key reference (SOURCE). **Strong inference: this Mac's running identity is Secure
  Enclave-backed.** After a relaunch of Telun the system log shows the process calling the Secure Enclave key service
  (`CryptoTokenKit … SEPClientObject: getKey`, then `operation`, section 3.5): strong device evidence that an enclave key is
  unwrapped and used at load. **Not obtained:** the app's own line `IDENTITY loaded protection=…` is not visible in the
  system log at all (the installed build's `NSLog` lines do not appear there; why is UNKNOWN). The software-identity concern (B-05) therefore **does not apply to this Mac** unless something else
  was loaded; a legacy software identity on another Mac would stay software forever (no migration).
- **Android (Galaxy S23 Ultra, `SM-S918B`, the device reports Android 17 / API 37).** The identity is an AndroidKeyStore
  EC P-256 key (alias `bridgey.identity.p256.v1`) generated **without** a StrongBox request and **without** attestation
  (SOURCE). **Measured on the phone (DEVICE): `IDENTITY loaded securityLevel=TRUSTED_ENVIRONMENT created=false`**, logged by the
  app after a restart: the existing key was **loaded, not regenerated**, and Keystore reports it as living in the
  **TEE, not StrongBox and not software**. This is the platform's own report through `KeyInfo.getSecurityLevel()` as read by
  the app; it is not an attestation (none exists for this key) and was not independently checked. The StrongBox feature of
  the phone (`strongbox_keystore=4`) is a device capability; the key does not use it.
- **TLS (assessment only).** Both existing keys are probably **not directly usable** as TLS keys: the Mac's key is a CryptoKit
  Secure Enclave reference, not a `SecKey`/`SecIdentity` (INFER); the phone's key authorises only `DIGEST_SHA256`, while AOSP
  comments say TLS stacks usually need `DIGEST_NONE` (DOC via a mirror; INFER). Both are to be tested on the device before
  any decision; either may mean a new key and so a re-pairing of that device.
- **Still open:** the Mac's own load line (`protection=…`) was not read; the owner relaunches Telun while a log is captured
  (section 6). If the log cannot be read, the smallest diagnostic change is described in section 6.

## 2. macOS: the identity as implemented

| # | Fact | Category |
|---|---|---|
| M1 | The identity is a Keychain **generic password** (`kSecClassGenericPassword`), service `dev.bridgey.identity`, in one of two accounts: `p256-signing-v1` (software) or `p256-secure-enclave-v1` (Secure Enclave). Not a `SecKey` item (`kSecClassKey`) | SOURCE (`Pairing.swift` ~6527–6760: `MacIdentity`, `KeychainAccess.system`) |
| M2 | Items are stored with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` and no `kSecUseDataProtectionKeychain`; on this Mac the item lives in `login.keychain-db` | SOURCE (the `add` closure); DEVICE (keychain path) |
| M3 | **Software store:** the data is the raw private scalar of a CryptoKit `P256.Signing.PrivateKey` (`SoftwareIdentityKey.rawRepresentation`). The private key is in the Keychain item data. Created by every identity before hardware-backed keys, and on a Mac without a Secure Enclave | SOURCE (`IdentityKey.swift`) |
| M4 | **Secure Enclave store:** the data is `"TSE1" ‖ SHA-256(blob) ‖ public key (65 B) ‖ blob`, where `blob` is CryptoKit's `dataRepresentation` of a `SecureEnclave.P256.Signing.PrivateKey`. It is a reference this Mac's Secure Enclave can unwrap, not the private key | SOURCE (`SecureEnclaveIdentityKey`, its comment) |
| M5 | The key is generated with `SecAccessControlCreateWithFlags(… AfterFirstUnlockThisDeviceOnly, .privateKeyUsage)` and `compactRepresentable: false`: usable after first unlock without a user prompt, this device only | SOURCE (`generate()`) |
| M6 | Every load of the enclave identity verifies the checksum, parses the stored public key, unwraps the blob in the enclave and signs a probe, checking the probe signature against the stored public key; an enclave that signs but not as the stored key is `malformed`. Signing for the protocol is ECDSA-SHA256, DER | SOURCE (`init(storedRepresentation:)`, private `init(key:publicKey:)`) |
| M7 | **Fallback:** a software key is created **only** when `SecureEnclave.isAvailable` is false. If the enclave exists but key creation fails, the identity stays `unavailable` and is retried: "no software fallback" | SOURCE (`createFirstIdentity`) |
| M8 | **Existing software identities are never migrated** to the Secure Enclave ("two stores, never migrated into each other … every pin stays valid"). No code path converts one into the other | SOURCE (comment and code; no migration function exists) |
| M9 | If both stores hold an item, neither key is used and neither is deleted (`conflict`). If nothing is stored on a Mac that already had a deviceId, the state is `lost` and a new key is **not** created silently; Reset Identity is the only way, and it creates a new key (every pin of this deviceId then stops matching) | SOURCE (`load`, `loadEnclaveIdentity`, `resetForRecovery`) |
| M10 | The app logs `IDENTITY loaded protection=<secureEnclave\|software>` when an identity is loaded (`Pairing.swift` ~6731); `identity.protection` is also readable in code | SOURCE |
| M11 | When the enclave refuses the stored reference (for example on other hardware), the state is `unavailable("will retry")`, which has **no recovery path** (recovery exists only for `lost`, `unreadable`, `conflict`) | SOURCE (`loadEnclaveIdentity`, `recoveryReason`) |

## 3. macOS: what is established about the existing key

### 3.1 Measured on this Mac (DEVICE, read-only)

Commands run (attributes only; **no `-g`, no `-w`, so no secret data was requested**):
`security find-generic-password -s dev.bridgey.identity -a p256-signing-v1` → **item not found** (exit 44);
`security find-generic-password -s dev.bridgey.identity -a p256-secure-enclave-v1` → found in
`/Users/tomaszach/Library/Keychains/login.keychain-db`, class `genp`, created and modified
`20261108163326Z` (identical, so never rewritten since creation). Also: `sysctl hw.model` → `Mac16,13`, arm64;
`sw_vers` → 27.0.1; `/Applications/Telun.app` is installed and running (PID 6553, started Fri 2026-12-04 18:34:09),
bundle id `dev.bridgey.mac`, signed with an Apple Development certificate (Team `YLZAY7AFSU`), hardened runtime.

### 3.5 Relaunch of Telun with a log capture (DEVICE, 2026-12-06, with the owner's permission)

Telun was quit (`tell application "Telun" to quit`) and started again (`open -a Telun`) while `log stream` ran with a filter on
`IDENTITY`. The old process (PID 6553) was replaced by PID 52061. Results:

- **The filtered stream captured no line.** A wider `log show` of the process for the next minutes (about 1,050 lines in 6 minutes)
  contains **no line of the app's own `NSLog` output** (none with `IDENTITY loaded`, `PAIRING` or `CONNECT`). So the unified log
  is not a source for `IDENTITY loaded protection=…` on this build; the reason (stripped or suppressed logging in the
  installed build, or another sink) is **UNKNOWN**.
- **What the system log does show at launch** (process 52061, 2026-12-06 23:50:29–35): `(CryptoTokenKit) SEPClientObject: getKey`,
  a connection to `com.apple.ctkd.token-client`, then `SEPClientObject: operation` at 23:50:29.080, 23:50:30.333 and 23:50:35.913.
  This is the process fetching a Secure Enclave key and performing operations with it: consistent with the load path
  (unwrap the stored reference, probe-sign) and with signing during reconnects. It is **device evidence that enclave key
  operations happen**, but it does not name the key (INFER: it is the identity key; no other enclave use of the app was found in the code read).
- **The identity item was not rewritten:** `mdat` is still `20261108163326Z`, equal to `cdat`, after the relaunch.
- The login keychain database was committed twice by the process at 23:50:30 (`securityd:atomicfile`). Which item was written is not
  identified; it was not the identity item (unchanged `mdat`); the trust registry's metadata updates on reconnect are the likely
  writer (INFER, not verified).

Conclusion for the Mac: the enclave store is the only identity store, the process uses the Secure Enclave key service at load,
and the identity item is intact. The protection level is **strongly indicated, not stated by the app**: the app's own value stays unread.

### 3.2 The questions of the task

| Question | Answer | Evidence |
|---|---|---|
| 1. Is the existing key stored in the Secure Enclave? | **Very probably yes.** The only store present is the enclave store; the code writes that account only for a `SecureEnclaveIdentityKey` and refuses to load it unless the enclave unwraps it and signs a probe | DEVICE (store, and the launch log of 3.5) + SOURCE (writer, loader) ⇒ INFER (strong). **Not obtained:** the app's own `protection=` value |
| 2. Is the private key non-exportable? | A Secure Enclave key's private part never leaves the enclave; what is stored is a wrapped reference | DOC (CryptoKit Secure Enclave, source comments); SOURCE |
| 3. Protected by Keychain metadata, or genuinely enclave-backed? | The item's Keychain metadata (accessibility, `ThisDeviceOnly`) is **not** what protects the private key; the enclave does. The Keychain item holds only a reference. A Keychain attribute alone would not prove either | SOURCE + DOC |
| 4. Which `SecKey` attributes establish the protection level? | **None apply.** The key is created by CryptoKit and stored as a generic password; it is not a `SecKey` Keychain item, so `SecKeyCopyAttributes` and `kSecAttrTokenID` (`kSecAttrTokenIDSecureEnclave`) cannot be queried for it | SOURCE; INFER (that no `SecKey` view of it exists without a new key) |
| 5. Reachable through the expected Keychain identity? | It is reachable as the generic-password item above, **not** as a `SecIdentity` (there is no certificate or `SecKey` item) | SOURCE; DEVICE (item class `genp`) |
| 6. Usable for the P-256 signing the app does? | Yes by design: `signature(for:)` → DER ECDSA-SHA256; the load probe-signs every time. Whether it signed on this Mac this week is not observed directly (the running app pairs and reconnects, which needs it) | SOURCE; INFER |
| 7. If the enclave is unavailable / creation fails | Identity `unavailable`, retried, nothing signed or presented; no software key | SOURCE |
| 8. Can it silently fall back to software? | **No**, for a Mac that has an enclave. A Mac without one creates a software key and reports `software` (and logs it) | SOURCE |
| 9. Can software identities be upgraded? | **No** (M8). A Mac with a legacy software store keeps it; the only way to a hardware key is Reset Identity (new key, new pairings), available only in recovery states | SOURCE |

### 3.3 Conclusive versus suggestive

- **Conclusive of the *type* of store:** the DEVICE listing (only `p256-secure-enclave-v1`) plus the SOURCE writer.
- **Suggestive, not conclusive, that the key works in the enclave today:** the app being up and paired.
- **Conclusive that the running identity is enclave-backed:** the line `IDENTITY loaded protection=secureEnclave` from a start of the
  installed build, or an in-app diagnostic; this was **not** obtained (sections 3.5 and 6). The `SEPClientObject` lines at launch are strong but indirect. Reading the item's data (`-g`/`-w`)
  would show the `TSE1` magic but would expose the stored reference and was deliberately not done.
- **System log attempts:** `log show` for `IDENTITY` (3 days, then the 3 minutes around the 2026-12-04 start) and a live `log stream` during
  a relaunch (3.5) returned no app line. The installed build's `NSLog` lines are not in the unified log, so this is **no evidence either way**.

### 3.4 What the installed apps are built from (relevant to later hardware tests)

- Phone: package `dev.bridgey.android` **0.6.0-rc.3+g32ca147**, versionCode 26, first installed 2026-09-13, last updated
  2026-12-04 19:43 (DEVICE). `32ca147` is the HEAD of the branch `integration/durable-forget` (SOURCE: `git log` of that
  branch); this branch's HEAD is `74550de`. INFER: the phone runs a Durable Forget build, not code of this branch.
  The identity-key code is the same family (generation "unchanged from the first release" per its comment), but this was not compared.
- Mac: `/Applications/Telun.app`, running since 2026-12-04 18:34; its source revision was not determined.

## 4. Android: the identity as implemented

| # | Fact | Category |
|---|---|---|
| A1 | Alias `bridgey.identity.p256.v1` in the provider `AndroidKeyStore`; `KeyPairGenerator` EC with `ECGenParameterSpec("secp256r1")`; purposes `PURPOSE_SIGN or PURPOSE_VERIFY`; digests `DIGEST_SHA256` only | SOURCE (`AndroidKeystoreIdentityKey.generate`) |
| A2 | **Not set:** `setIsStrongBoxBacked`, any attestation challenge, user-authentication requirements, key validity windows, biometric invalidation. So StrongBox was **never requested**, no attestation exists for the key, and signing needs no user presence | SOURCE (the builder has no such call); the code comment says StrongBox is "deliberately not requested" |
| A3 | Generation parameters are "unchanged from the first release (same alias and parameters)"; the app first installed on the phone 2026-09-13 | SOURCE (comment); DEVICE (install time); INFER: the existing key was generated with these parameters, in September |
| A4 | The public key is read from `store.getCertificate(alias).publicKey` (the placeholder self-signed certificate Keystore creates for a generated key pair); signing uses `store.getKey(alias)` and `Signature("SHA256withECDSA")` (DER) | SOURCE |
| A5 | **Security-level inspection exists:** `KeyFactory.getInstance(key.algorithm, "AndroidKeyStore").getKeySpec(key, KeyInfo::class.java)`; on API 31+ `info.securityLevel`, otherwise `isInsideSecureHardware` (which cannot tell StrongBox from TEE); any exception gives `UNKNOWN` (not a claim of hardware). The result is logged once, at coordinator construction: `IDENTITY loaded securityLevel=<…> created=<bool>` | SOURCE (`securityLevel()`, `PairingCoordinator.kt` ~553) |
| A6 | The private key is not exportable through the Keystore API (an opaque `PrivateKey`) | DOC (Android Keystore documentation; `getEncoded()` returns null for such keys) |
| A7 | **Lifecycle:** `open(hadIdentity)`: alias present → load; alias absent and the installation never had an identity → create; alias absent but the installation had one → `LOST` (no key created, recovery needed). `reset()` deletes the alias and creates a new key (explicit Reset identity only) | SOURCE (`IdentityLifecycle`) |
| A8 | **No gate on the level:** nothing in the app refuses or warns on `SOFTWARE`/`UNKNOWN` (`hardwareBacked` is not used outside `IdentityKey.kt`). A device whose Keystore is software-only would run with a software-level key and log it | SOURCE (`rg`) |
| A9 | `allowBackup="false"`; Keystore keys are never backed up, so a restored deviceId cannot come without its key | SOURCE (comment, manifest per B-09); DOC (general) |

### 4.1 Measured on the phone (DEVICE, read-only through `adb`)

`adb` over wireless debugging (`SM-S918B`, product `dm3qxeea`). Commands: `getprop ro.product.model|ro.build.version.release|ro.build.version.sdk|ro.product.device`,
`pm list features` (filtered), `pm list packages` (filtered), `dumpsys package dev.bridgey.android` (version fields), `logcat -d` (lines containing `IDENTITY`).

- Model `SM-S918B` (Galaxy S23 Ultra), `ro.build.version.release=17`, `ro.build.version.sdk=37`. **Discrepancy:** project notes say
  Android 16; the device reports 17 (API 37). Not investigated further.
- Features present: `android.hardware.hardware_keystore=200`, `android.hardware.strongbox_keystore=4`,
  `android.software.device_id_attestation`. These state what the **device** offers (DOC: the platform features for a hardware
  keystore and a StrongBox keymaster); they say nothing about where **this key** lives.
- App `dev.bridgey.android` installed (section 3.4). Before the restart `logcat -d` held **no `IDENTITY` line** of the app (the
  buffer had rotated or started after the last app start): UNKNOWN at that time; see 4.3 for the line obtained after the restart. A separate `adb logcat … Bridgey:V …` process (PID 92907, serial `7tv49x9thq6dv88p`) was already
  running on this Mac, capturing the phone; where it writes is unknown and it was **not touched**.

### 4.3 The measurement of the existing Android key (DEVICE, 2026-12-06, with the owner's permission)

Read-only except one app restart: `adb shell am force-stop dev.bridgey.android`, then
`adb shell monkey -p dev.bridgey.android -c android.intent.category.LAUNCHER 1`, then `adb logcat -d -v time` filtered to `IDENTITY`.
The new process (`pidof` = 15665) logged at 23:34:49:

`I/Bridgey (15665): IDENTITY loaded securityLevel=TRUSTED_ENVIRONMENT created=false`

- `created=false`: the key found under the alias was **loaded**, so this is the pre-existing identity key, not a freshly
  generated one (no new identity, no pins affected).
- `TRUSTED_ENVIRONMENT`: the level `KeyInfo.getSecurityLevel()` reports for this key on API 37. Hardware-backed in the TEE; not StrongBox
  (consistent with A2); not software. (`UNKNOWN` would have been the fallback of the code on any exception; it was not.)
- What it does **not** prove: it is the platform's self-report as read by the app, not remote attestation; it does not say
  which keymaster implementation or which Keystore version holds the key; the key's generation date is not in the output
  (INFER: September, A3). The unrelated lines (`INTERNAL_IDENTITY` from Google Play services) in a loose `IDENTITY` search are not the app's.
- Side effect of the test: the app process restarted once; its connections reconnected by themselves (not checked beyond the
  process starting). No key, pairing or trust state was touched.

### 4.4 After a full phone reboot (DEVICE, 2026-12-07, owner restarted the phone; persistence check P3)

Read only: `adb -s R5CTC1AC2MB shell uptime` (up 1 min, so a real reboot), `pidof dev.bridgey.android` = 7723 (new process), `logcat -d`
filtered to `IDENTITY loaded|created|lost`. The app logged at 18:26:59:

`I/Bridgey (7723): IDENTITY loaded securityLevel=TRUSTED_ENVIRONMENT created=false`

- VERIFIED ON DEVICE: the identity key **survived a reboot**; the existing key was loaded (`created=false`), not regenerated; the level is
  unchanged (`TRUSTED_ENVIRONMENT`, not StrongBox). No `lost` line.
- Not covered: whether the pairing/trust still works after the reboot (not checked), app data restore, clear-data, OS update.
- The phone is visible twice in `adb devices` (USB and Wi-Fi, one device); commands target the USB serial.

### 4.2 The questions of the task

| Question | Answer | Evidence |
|---|---|---|
| 1. In Android Keystore? | Yes by construction (alias in the `AndroidKeyStore` provider) | SOURCE |
| 2. Hardware-backed? | **Yes, as reported by Keystore** (`TRUSTED_ENVIRONMENT`, `created=false`); platform self-report, not attested | DEVICE (4.3) |
| 3. Level: SOFTWARE / TEE / STRONGBOX | **TEE (`TRUSTED_ENVIRONMENT`)**; not StrongBox (never requested, and reported as TEE), not software | DEVICE (4.3); SOURCE |
| 4. Is StrongBox available on the S23 Ultra? | The device advertises the StrongBox feature (version value 4) | DEVICE (capability only) |
| 5. Was StrongBox requested at the actual key generation? | No (A2) | SOURCE; the actual key's generating build is INFER (A3) |
| 6. P-256 and the signing operations? | P-256, `SHA256withECDSA` signing, SHA-256 digest only | SOURCE |
| 7. Exportable? | No | DOC (A6) |
| 8. Reliable level evidence for the existing key? | **`KeyInfo.getSecurityLevel()` (API 31+) is the right, sufficient local evidence**; the app calls it and logs it (A5) and it was read (4.3). **Key attestation is not available for the existing key**: an attestation chain requires an attestation challenge at generation (DOC), which A2 shows was not set | SOURCE; DOC; INFER |
| 9. Invalidated, deleted or unavailable key | Alias missing on an installation that had an identity → `LOST`, no silent regeneration; `reset()` is explicit. Keys are removed when the app is uninstalled (DOC), and the identity flag lives in the app's preferences | SOURCE; DOC |
| 10. Fallback? | None in the app. The platform may create a software-level key if there is no secure hardware, and the app would then only log `SOFTWARE` (A8) | SOURCE |

## 5. Evidence table (summary)

| Statement | Category |
|---|---|
| Mac identity is a Keychain generic password with a CryptoKit blob; not a `SecKey` | SOURCE |
| This Mac has only the Secure Enclave store item (created 2026-11-08), no software store | DEVICE |
| Existing software identities are never migrated; no silent software fallback on a Mac with an enclave | SOURCE |
| This Mac's process calls the Secure Enclave key service (`CryptoTokenKit SEPClientObject`) at launch; the identity item is unchanged | DEVICE (system log, attributes) |
| This Mac's running identity is enclave-backed | INFER (strong); the app's own `protection=` value not obtained (UNKNOWN) |
| Android key: EC P-256, SIGN/VERIFY, SHA-256 only, StrongBox not requested, no attestation | SOURCE |
| The S23 advertises hardware keystore and StrongBox features | DEVICE (capability) |
| The existing Android key is loaded (not regenerated) and Keystore reports `TRUSTED_ENVIRONMENT` | DEVICE (platform self-report, not attested) |
| The Android key is not in StrongBox | SOURCE (never requested) + DEVICE (reported as TEE) |
| `KeyInfo.getSecurityLevel` can report the level of the existing key; attestation cannot (no challenge at generation) | DOC + SOURCE |
| The phone runs a build from the Durable Forget branch (`g32ca147`) | DEVICE + SOURCE ⇒ INFER |
| The phone reports Android 17 / API 37 | DEVICE |

## 6. How to measure it (and the smallest diagnostic, not implemented)

Safe, non-destructive ways, none of which changes keys or pairings:

**macOS**
1. Done: Keychain attribute listing without data (section 3.1).
2. Done: relaunch with `log stream` (section 3.5); the app's own line is **not** in the unified log. Not worth repeating.
3. Smallest diagnostic change (**not made**), now the way to get the app's own value: show `identity.protection` (and the store name) in
   the existing diagnostics export or About panel. The value already exists in code; it is a read-only display.
   Reading the item's data to look at the `TSE1` magic is possible but would expose the stored reference and is not recommended.

**Android** — **done** (section 4.3): force-stop and relaunch with the owner's permission, then `logcat -d` filtered to `IDENTITY`.
Do **not** use `run-as`, `adb backup`, `dumpsys` of key stores or any export: none is needed. If the line is ever needed again
without a restart, the smallest diagnostic change (**not made**) is to surface `securityLevel()` in the existing diagnostics
export. Attestation (a new key with a challenge) is **not** an option for the existing key and would mean a new identity.

Evidence to record per device (from the T7 checklist): model, OS version, app build, key identity as a **fingerprint** of the
public key only, the log line with its timestamp.

## 7. TLS 1.3 mTLS compatibility (assessment only)

| Question | macOS | Android |
|---|---|---|
| Is the existing identity key a P-256 signing key a TLS stack could use? | Yes as an algorithm (`ecdsa_secp256r1_sha256`); **but** it is a CryptoKit Secure Enclave reference, not a `SecKey` | Yes as an algorithm; **but** the key authorises only `DIGEST_SHA256` |
| Can the TLS stack sign with it without exporting the key? | **UNKNOWN.** Network.framework takes a `sec_identity_t` made from a `SecIdentity` (a `SecKey` plus a certificate in a Keychain); no API that turns a CryptoKit enclave key into one was found in this repository or in the sources read. A custom signing callback in Network.framework was not found either. INFER: the existing key would not be usable; a new `SecKey` in the enclave would be needed (a new key, a new `mfp`, re-pairing every phone's pin of this Mac). To be settled by experiment SP-02(b) | **Plausible, untested.** Keystore `PrivateKey` objects can be returned by an `X509ExtendedKeyManager` to JSSE/Conscrypt, so no export is needed (DOC). Concern: AOSP comments (via a mirror) say that keys used for TLS client/server authentication usually must authorise `DIGEST_NONE`, because TLS stacks hash first and sign the digest, and Conscrypt lists `NONEwithECDSA`. The existing key has `DIGEST_SHA256` only, so it may be refused in a handshake. Whether Conscrypt would call `SHA256withECDSA` or `NONEwithECDSA` on it is **UNKNOWN** (SP-03). If a new key with `DIGEST_NONE` is needed, the phone gets a new identity and every Mac's pin of it must change |
| Certificate | none exists; a self-signed X.509 would have to be built around the key (not designed or generated here) | Keystore creates a placeholder self-signed certificate with a generated key pair; its suitability for pinning by SPKI was not examined |
| Hardware-backed signing invoked by the TLS provider | not established | not established |
| Platform version relevance | the SDK in use is 27.2; the deployment target is 13.0 | the phone reports API 37; `minSdk` is 26 (platform TLS 1.3 only from API 29, DOC) |

Classification: **Proven by existing code:** both keys sign P-256 ECDSA-SHA256 for the QR/session handshake. **Supported by documented APIs:**
Keystore keys in TLS client authentication; Secure Enclave `SecKey` identities in Network.framework (for keys created as `SecKey`).
**Plausible but untested:** the Android key as a TLS key; a software legacy key imported as `SecKey` (not this Mac's case). **Unknown:** the Mac enclave
CryptoKit key as a TLS key; the effect of `DIGEST_SHA256`-only on a TLS handshake. Nothing was implemented, generated or changed.

Sources used: [Android Keystore system](https://developer.android.com/privacy-and-security/keystore),
[AOSP commit comment on TLS keys and `DIGEST_NONE` (mirror)](https://gitlab.e.foundation/e/os/android_frameworks_base/-/commit/768695a899825561a61f70740f642be0ed35c39f),
[Conscrypt capabilities](https://android.googlesource.com/platform/external/conscrypt/+/0f686689abdab1f39928440066c8278fe54f9245/CAPABILITIES.md).
They were read as search summaries; the AOSP claim should be checked against the current tree.

## 8. Risks and limitations

| Risk | Detail | Category |
|---|---|---|
| Existing software identity stays software | On a Mac with the legacy store, only Reset Identity changes it, and that invalidates every pin. Not the case for **this** Mac | SOURCE; DEVICE |
| Silent software fallback | Mac with an enclave: none. Mac without: software, reported. Android: the app never checks the level; a software-level key would only be logged | SOURCE |
| Enclave reference on other hardware | If the item reached a different Mac, the enclave would refuse it and the state would be `unavailable("will retry")`, **with no recovery UI** (M11). `…ThisDeviceOnly` is meant to keep the item off other devices (DOC) so that a restored Mac would more likely be `lost` (recovery possible). Real behaviour after a restore or a new Mac: **UNKNOWN** | SOURCE; INFER |
| Signer change for the Mac app | The identity item was created by an app signed with an Apple Development certificate; a differently signed (Developer ID / notarised) build may need the item's access control to allow it, which could prompt or fail. The filtered entitlement dump showed no `keychain-access-groups` line. **UNKNOWN** | DEVICE; INFER |
| Key invalidation after OS or device changes | Android: Keystore keys survive OS updates in normal cases; a factory reset, uninstall or `allowBackup=false` restore means no key (the app then creates a new identity with a new deviceId, or reports `LOST`). Mac: an erase or a new Mac means no item (`lost`/new). Details beyond the code were not tested | SOURCE; DOC; UNKNOWN |
| **Uninstall deletes the Android key** | Reinstalling a build through a path that uninstalls first (for example a different signing key) deletes the Keystore key and so the phone's identity: every Mac's pin of it would stop matching. Updating in place keeps it. Hardware tests must install by update only | DOC; INFER |
| Security level can change if a key is regenerated | StrongBox cannot be added to an existing key; asking for it means a new key and a new identity | SOURCE (comment); DOC |
| StrongBox performance | not measured; the code chose the TEE for reconnect signing while locked (comment) | SOURCE |
| Attestation | not available for the existing Android key (no challenge at generation); would require a new key | DOC; SOURCE |
| Reset or regeneration as recovery | Automatic regeneration is **not** proposed: a new key means a new identity, every peer's pin stops matching, pairings must be repeated (this is why both apps stop in `lost`/recovery states instead of creating one) | SOURCE |
| Limits of this audit | one Mac and one phone; the Mac's app log and the phone's log line were not obtained; no key data was read; the source revision of the installed Mac app is unknown | — |

## 9. Recommended next diagnostic step

- **macOS:** the relaunch capture was done and gave no app line (3.5). To obtain the app's own value, decide whether to add the
  protection level to the diagnostics export (a read-only display; not implemented here).
- **Android:** done: `securityLevel=TRUSTED_ENVIRONMENT created=false` (4.3). The next Android step is the TLS-related question 4 in section 10, not a further level check.
- Both are read-only with respect to keys and trust. Neither should be combined with a Forget or pairing test in the same step.

## 10. Questions that still need the real devices

1. Mac: the app's own value of `protection` on the running build (expected `secureEnclave`; indicated by the store and by the `SEPClientObject` log lines of 3.5, but not stated by the app; the installed build's `NSLog` is not in the unified log).
2. Mac: whether a differently signed release build can still load the existing item (and without a prompt).
3. ~~Phone: the value of `IDENTITY loaded securityLevel=…`~~ **Answered:** `TRUSTED_ENVIRONMENT`, `created=false` (4.3). Open: whether a second reading after a phone reboot gives the same (persistence check P3).
4. Phone: whether the existing key (SHA-256 only) can sign in a Conscrypt TLS 1.3 handshake (client and server roles) without `DIGEST_NONE`.
5. Mac: whether any API turns the CryptoKit enclave key into a TLS identity, or a new `SecKey` is required (SP-02).
6. Phone: whether the build on the phone (`g32ca147`) and the build of this branch use the same key lifecycle (same alias, same parameters), and how to install the test build as an update, not a reinstall.
7. Behaviour of both apps after restart, restore, clear-data and OS update (the persistence checks of the T7 checklist).
8. Why the log buffers held no `IDENTITY` lines (retention or redaction), so the next capture is planned correctly.
9. The OS version discrepancy: the project notes say Android 16, the device reports Android 17.

## 11. State

HEAD `74550de`, branch `feature/multi-mac-attention`; no commit, stash, reset or branch change; no file changed except this report.
Read-only commands run on the Mac: `sysctl`, `sw_vers`, `security find-generic-password` (attributes only), `log show`, `ps`, `defaults read`,
`codesign -d`; on the phone through `adb`: `getprop`, `pm list …`, `dumpsys package`, `logcat -d`, and, with the owner's explicit
permission, one `am force-stop` and one `monkey` launch of the Telun app (section 4.3). Nothing was installed, deleted or written
on either device. The Mac app Telun was quit and relaunched once (section 3.5), by `osascript` and `open -a`.

## 12. Follow-up (2026-12-07): is the Mac key really in the Secure Enclave, is Android TEE enough?

Read only; no key, Keychain or app change. One throwaway script in the scratchpad (outside the repo) only asked `SecureEnclave.isAvailable`.

### 12.1 Mac: Secure Enclave
| Claim | Evidence | Category |
|---|---|---|
| This Mac offers a Secure Enclave to CryptoKit | `SecureEnclave.isAvailable = true` from an independent script (`Mac16,13`, Apple silicon) | VERIFIED ON DEVICE |
| The only identity item is the enclave one | Keychain holds `p256-secure-enclave-v1`, `p256-signing-v1` absent (section 3.1) | VERIFIED ON DEVICE |
| That account can only hold an enclave key | it is written only by `SecureEnclaveIdentityKey` (IdentityKey.swift:75-84, `SecureEnclave.P256.Signing.PrivateKey`); the stored value is a CryptoKit enclave reference, not key material (IdentityKey.swift:54-59); load goes through `SecureEnclave.P256.Signing.PrivateKey(dataRepresentation:)`, which refuses a non-enclave blob (:95), then a probe signature is checked against the stored public key (:99-104) | VERIFIED IN SOURCE |
| The enclave is used at app start | `CryptoTokenKit SEPClientObject getKey/operation` at relaunch (section 3.5) | VERIFIED ON DEVICE (suggestive, not tied to the app's own call) |
| The running app is in state `available` with `protection=secureEnclave` | the app's own `IDENTITY loaded protection=` line is not visible in the unified log | UNKNOWN (directly), INFERENCE: yes, because signing needs the loaded key |

Conclusion: Secure Enclave is **very probable to certain by construction** (source guarantees that this item is an enclave reference and that load proves an enclave signature). The only missing piece is the app's own confirmation line. Smallest closing step (not done): show `protection` in the diagnostics export.

### 12.2 Android: is TEE enough?
- Fact: `TRUSTED_ENVIRONMENT` = key material is generated and used inside the TEE (TrustZone), not exportable to the app or the OS. VERIFIED ON DEVICE (self-report, not attestation).
- Fact: the phone advertises `android.hardware.strongbox_keystore` (section 4.1), so StrongBox could be requested. The code does not request it (A2). DOCUMENTED PLATFORM CAPABILITY.
- Against what is TEE enough: remote or app-level attackers (cannot copy the key off the phone; root or a compromised OS still cannot read it); backups and clones (key never leaves the device). INFERENCE from the platform model.
- Against what it is not: a compromised OS or root **can still ask the TEE to sign** (the key has no user-auth requirement, A2), so TEE protects against theft, not against use while the phone is compromised. StrongBox would not change that either. StrongBox adds a separate tamper-resistant chip: better against physical/side-channel and TEE-vulnerability attacks, with slower operations and fewer algorithms. Not needed for the stated threat model of a local-first pairing identity; a defence-in-depth upgrade.
- Mac comparison: the Secure Enclave is closer to StrongBox in isolation than the TEE is. The two platforms are therefore not equal; the weaker link is Android, but it is the same class of protection ("not extractable").
- Recommendation (assessment, not a decision): TEE is **sufficient for the current threat model** (key theft, backup/clone, app-level attacks). Switching to StrongBox needs a new key, hence re-pairing; defer it to the TLS key decision (SP-03), where a new key is needed anyway, and request StrongBox with fallback to TEE then. Whether it is "enough" for a release is an owner/crypto-review decision: UNKNOWN until attestation or a reviewer.

## 13. Owner Q&A (2026-12-07), recorded

Category for all of 13.1-13.3: DOCUMENTED PLATFORM CAPABILITY / INFERENCE unless a source line is given. Nothing here was measured on a device.

### 13.1 Does the Secure Enclave verify identity? (and TPM)
- No. The Secure Enclave, the Android Keystore (TEE/StrongBox) and a TPM only generate, hold and use a private key (sign inside, key never leaves). They prove **possession of a key**, not who the owner is.
- Identity is decided by the counterparty: in Telun by QR pairing and the pinned public key in the trust registry, then a signature check on every connection.
- User verification (Touch ID / Face ID) is a separate, optional access-control flag on the key. Telun does not use it: the Mac key is created with `.privateKeyUsage` only (IdentityKey.swift:77) so background reconnects sign without a prompt; the Android key has no user-authentication requirement (A2).
- A TPM is the same class as the Secure Enclave (PC world; additionally measures boot state, PCRs, used by BitLocker and attestation). Android and Apple have no TPM. Relevant only for a possible Windows client; not measured here.

### 13.2 Where does the identity key live while and after signing?
- The private key stays inside the Secure Enclave (Mac) or the TEE (Android). The app process never holds its bytes; it holds a handle. On the Mac the stored value is CryptoKit's `dataRepresentation`, a reference that only this Mac's Secure Enclave can unwrap (IdentityKey.swift:54-59) (VERIFIED IN SOURCE). On Android the app holds a Keystore key reference by alias; the signing request goes to the Keystore service and returns only the signature (DOCUMENTED PLATFORM CAPABILITY).
- So a memory dump of the app does not reveal the identity private key; the stored reference is useless on another machine/phone.
- What a local attacker **can** still do: if code runs as the app (or root/OS compromise), it can ask the enclave/TEE to sign while that state lasts. Possession of the key is not stolen, use of it is (see section 12.2). On the Mac, other processes of the same user are limited by the Keychain item's access control; not measured here (UNKNOWN).
- What **is** in ordinary process memory: the public keys and pins (not secret), the per-connection ephemeral ECDH keys and derived session keys, and the QR pre-shared secret during pairing. These are software values, short lived (session or pairing). A memory dump or debugger on a compromised device could expose a live session's keys, not the identity key. Zeroisation behaviour of these was not audited here: UNKNOWN.
