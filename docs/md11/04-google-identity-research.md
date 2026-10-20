# BRIDGEY — RESEARCH: GOOGLE IDENTITY & NATIVE CROSS-DEVICE CAPABILITIES

Research only (no code changed). Sources checked **2026-10-13**. Repository baseline:
`feature/multi-device` at `a568282`.

Central question: can Bridgey use Google's native infrastructure to improve device identity,
user authentication, first pairing, trust, discovery and recovery — without giving up local-first
operation or weakening its security model?

Labels used below: **verified** (official source or code), **reasoned** (our inference),
**hypothesis** (needs an experiment).

---

## A. Executive summary

- Google offers **nothing that can safely replace** Bridgey's device identity, trust or transport.
- Two things can **complement** it:
  1. an optional "same Google account" signal at pairing time, bound to that pairing (hypothesis,
     experiment E1);
  2. Nearby Connections as a possible future offline transport — Android ↔ macOS interop beyond
     Wi-Fi LAN is not documented (hypothesis, E4).
- The most valuable finding is **not from Google**: the identity key is a software Keychain key on
  the Mac and an AndroidKeyStore key without StrongBox or attestation on Android. Moving it into
  the Secure Enclave / StrongBox (+ key attestation) is the cheapest real security improvement.
- Hard limits (verified): Cross device SDK archived; Quick Share has no third-party API; FCM does
  not support macOS; Play Integrity, App Attest and passkeys need our own backend; Google
  documents ID-token verification on a server — verification by the peer device is technically
  possible but not a documented pattern.

---

## Current Bridgey baseline (verified from code)

| Area | Implementation |
|---|---|
| Device identity (Android) | `device_id` = random UUID in SharedPreferences `bridgey` (`BridgeyApplication.onCreate`); P-256 key alias `bridgey.identity.p256.v1` in AndroidKeyStore (`AndroidIdentity`, end of `PairingCoordinator.kt`) — no StrongBox, no attestation challenge |
| Device identity (macOS) | `deviceID` in UserDefaults; P-256 signing key in Keychain `dev.bridgey.identity` / `p256-signing-v1`, this-device-only (`MacIdentity`, `core/identity/README.md`) — not Secure Enclave |
| Pairing | ephemeral ECDH + SAS confirmed on both devices + confirmation proof + identity signature over the transcript (`authTranscript`, `Crypto.confirmationProof`) |
| Trust | pinned identity key per `deviceId`, never rebound (`DeviceRegistry.evaluate/remember`); macOS in Keychain (`MacTrustRegistry`); **Android in plain SharedPreferences `bridgey.trust`**; removed on `forget` |
| Discovery / transport | mDNS (`NsdDiscoveryService`, `BonjourDiscovery`); TCP + AES-GCM |
| Google / cloud | none — no `play-services`, Firebase or Google SDKs in the builds |
| Reinstall (Android) | new `device_id` + new key → peers see a new device; the old one must be forgotten manually |

---

## B. Capability matrix

| Capability | API / service | Android | macOS | Backend | Internet | Stable device identity | Guarantees | Readiness | Relevance |
|---|---|---|---|---|---|---|---|---|---|
| Google sign-in | Credential Manager + Sign in with Google (`GetGoogleIdOption`) | Yes | No (see next row) | Recommended ¹ | Yes | No (account, `sub`) | Google-signed ID token, `aud` = client ID, nonce | Production | Medium (bootstrap) |
| Google sign-in on Mac | GoogleSignIn-iOS (macOS via browser) | — | Yes | Recommended | Yes | No | ID token; nonce in newer versions | Production | Medium |
| Legacy Google Sign-In | `play-services-auth` GoogleSignInClient | Deprecated | — | — | — | — | — | To be removed | Do not use |
| Passkeys | Credential Manager / WebAuthn | Yes (API 28+) | Yes (Apple) | **Yes** (RP server, domain) | For registration | No | Asymmetric key bound to the RP | Production | Low (no account service) |
| Nearby Connections | Play services Nearby (Android), Swift SPM (Apple) | Yes | Partial ² | No | No | No | Encrypted; symmetric accept | Android production; Swift unclear | Medium (future offline transport) |
| Cross device SDK | — | Preview | No | — | — | — | — | **Archived 2026-04-17** | Dead end |
| Quick Share | — (user feature only) | No API | No | — | — | — | — | No API | Dead end |
| Nearby Messages | Play services | Shut down | — | Google | Yes | No | — | Shut down | Dead end |
| Hardware key | AndroidKeyStore / StrongBox | Yes / Unknown on S23 | — | No | No | Yes (key) | Non-exportable key | Production | **High** |
| Key attestation | Android Keystore attestation | Yes | Peer can verify the chain | Recommended | For CRL | Yes (attests the key) | Chain to Google root; TEE / StrongBox | Production | Medium–high |
| Secure Enclave | CryptoKit `SecureEnclave.P256` | — | Yes (Apple silicon) | No | No | Yes (key) | Non-exportable key | Production | **High** |
| App Attest | DeviceCheck `DCAppAttestService` | — | macOS 11+ (`isSupported` to verify) | **Yes** | Yes | No (app instance) | Attests the app instance | Production | Low |
| Play Integrity | Play Integrity API | Yes | No | **Yes** | Yes | No | App / device / account verdicts; 10,000 requests/day default | Production | Low (server-mediated only) |
| ANDROID_ID | `Settings.Secure.ANDROID_ID` | Yes | — | No | No | Partial (signing key × user × device; survives reinstall) | Not cryptographic | Production | Low (hint only) |
| FCM | Firebase Cloud Messaging | Yes | **No** ³ | **Yes** | Yes | No | — | Production | Low |

1. Google: "send `getIdToken()` to your server" ([SIWG implementation](https://developer.android.com/identity/sign-in/credential-manager-siwg-implementation)). The token is a JWT verifiable against the JWKS `https://www.googleapis.com/oauth2/v3/certs` with `aud`, `iss`, `exp` checks ([verify ID token](https://developers.google.com/identity/gsi/web/guides/verify-google-id-token)); fetching keys needs internet.
2. Swift package lists macOS 10.15 via SPM ([Package.swift mirror](https://chromium.googlesource.com/external/github.com/google/nearby-connections/+/a977a6bd7c85b417919111bf98c139be782ce6cc/Package.swift), found via search); README lists Wi-Fi LAN, BLE, AWDL for Apple ([README](https://github.com/google/nearby/blob/main/connections/README.md)). Maintainer statements 2023–2024: Android ↔ iOS only on the same Wi-Fi; offline only Android ↔ Android ([discussion #2447](https://github.com/google/nearby/discussions/2447)). Nothing documented for macOS ↔ Android beyond that.
3. [Firebase Apple platform support](https://firebase.google.com/docs/ios/learn-more): Cloud Messaging not supported on macOS.

---

## C. Existing Bridgey versus Google

| Capability | Classification |
|---|---|
| Cryptographic device identity | Already implemented; **improve natively** (Secure Enclave / StrongBox / attestation). Google identity would duplicate and weaken it. |
| Pairing (ECDH + SAS) | Already implemented adequately; Google could **complement** with an optional same-account signal. |
| Trust registry | Already implemented; Android stores it unencrypted (own improvement, not Google). |
| LAN discovery | Already implemented (mDNS); Nearby would **duplicate** it on the same Wi-Fi. |
| Offline / no shared Wi-Fi | **Requires verification** (Nearby BLE/AWDL Android ↔ Mac not documented). |
| User / account identity | Google could **complement** (`sub`); local verification possible, documented only server-side. |
| Recovery after reinstall / loss | Google could complement **only with a backend**; ANDROID_ID gives a hint only. |
| Rendezvous outside LAN, wake-up | **Not suitable** without a backend; FCM not on macOS. |
| App / device integrity | **Requires verification / not suitable**: Play Integrity and App Attest need a server; key attestation can be checked by the peer. |

---

## D. Three architectures

### 1. Fully local (today + hardening)
- **Flow:** existing pairing (ECDH + SAS) plus: identity key in Secure Enclave / StrongBox; Android
  sends its key-attestation chain to the peer, the Mac verifies it locally against the Google root
  (CRL when online); optional QR code as out-of-band confirmation of the key fingerprint.
- **Trust boundary:** the devices and the user confirming the SAS only.
- **Failure modes:** reinstall = new device; old one must be forgotten.
- **Privacy / cost:** maximum privacy; no operating cost.

### 2. Google-assisted bootstrap (optional)
- **Flow:**
  1. user optionally signs in with Google on both devices (Android Credential Manager, Mac GoogleSignIn);
  2. during pairing, over Bridgey's already encrypted channel, the devices exchange ID tokens, each
     with `nonce = H(pairing transcript)`;
  3. each side verifies the other's token locally (JWKS signature, `aud` ∈ our client IDs, `iss`,
     `exp`, nonce);
  4. a matching `sub` is shown as an extra "same Google account" signal;
  5. **the SAS stays mandatory**;
  6. only a hash of `sub` is stored with the trust record (warn "different account" on later pairings).
- **Trust boundary:** Google asserts only "this token was issued for account X, our app and this
  pairing" — nothing about the device.
- **Failure modes:** no internet / Google → the step is skipped; paired devices keep working
  (Google is not used after pairing).
- **Cost:** Google Cloud project with OAuth clients (Android client bound to package + SHA-1,
  iOS/macOS client), consent screen; **no own backend**; risk that local verification is not a
  supported pattern.
- **Privacy:** ID tokens contain email and name; they only travel between the two peers and are not stored.

### 3. Optional cloud-assisted recovery / rendezvous
- **Flow:** own backend verifies the ID token and keeps an encrypted list of devices / identity-key
  bindings per `sub` — for rendezvous outside the LAN, revocation propagation and re-binding after
  reinstall.
- **Why a backend is unavoidable:** Google offers no peer rendezvous or push for macOS (FCM does not
  support macOS).
- **Trust boundary:** the backend becomes a participant; a compromised account can add devices unless
  local confirmation is still required.
- **Cost:** operations, GDPR, retention.

---

## E. Recommendation
- **Short term — architecture 1:** Secure Enclave / StrongBox, peer-verified Android attestation,
  encrypted trust registry on Android, forget/reinstall UX. Best security/cost, no dependency.
- **Medium term — architecture 2 as an optional experiment**, only if E1 proves local verification
  and transcript binding on both platforms.
- **Architecture 3 — not now:** no proven need; adds a backend a local-first product does not require.

---

## F. Minimal experiments (not started)

| # | Hypothesis | API | Success | Failure | Internet / backend |
|---|---|---|---|---|---|
| **E1** | An ID token from Credential Manager (S23) and from GoogleSignIn (Mac), with nonce = transcript hash, can be verified locally by the other device, and a matching `sub` is reliable | Credential Manager `setNonce`, GoogleSignIn nonce, JWT library, JWKS | Both verify signature, `aud`, `exp`, nonce; matching `sub`; a token with a different nonce is rejected | Nonce cannot be set on Mac, `aud` cannot be constrained reliably, or local verification fails | Internet yes (sign-in, JWKS); backend no |
| E2 | The Mac can hold the identity key in the Secure Enclave without special entitlements; the S23 has StrongBox | CryptoKit `SecureEnclave.P256`, `setIsStrongBoxBacked` / `FEATURE_STRONGBOX_KEYSTORE` | Key created, signs, survives restart | No support / entitlement required | No |
| E3 | The Mac verifies the S23 key-attestation chain locally (Google root, security level, challenge = pairing nonce) | `setAttestationChallenge`, X.509 on Mac, CRL | Chain valid, level TEE / StrongBox | Chain not verifiable / unusual Samsung format | CRL yes |
| E4 | Swift Nearby Connections on macOS discovers and connects to the S23 | SPM `google/nearby`, Play services Nearby | Connection on Wi-Fi LAN; bonus: without shared Wi-Fi | Does not build for macOS / no interop | No |
| E5 | `DCAppAttestService.isSupported` on the M4 | DeviceCheck | `true` | `false` | Server for real use |

Security notes for all experiments: tokens and attestation data stay between the two devices; no
production behaviour or wire protocol changes; experiments run in an isolated dev build.

---

## G. Prioritised opportunities

| # | Opportunity | User value | Security | Effort | Risk | Google/cloud dependency | Evidence |
|---|---|---|---|---|---|---|---|
| 1 | Secure Enclave / StrongBox identity key | Low (invisible) | High | Small | Low | None | High |
| 2 | Encrypted trust registry on Android | Low | Medium | Small | Low | None | High |
| 3 | Peer-verified key attestation | Low | Medium | Medium | Medium | Google root / CRL | Medium (E3) |
| 4 | Optional same-account signal (E1) | Medium | Low–medium | Medium | Medium | Google at pairing only | Medium–low |
| 5 | Nearby as offline transport (E4) | Potentially high | Neutral | Large | High | Play services on Android | Low |

---

## H. Open questions
- Does Google support verifying an ID token on a peer device? Documentation only describes servers.
- Which `aud` values do Android and Mac tokens carry? The peer must accept several client IDs.
- Does the nonce work reliably in the current GoogleSignIn on macOS?
- Does the S23 have StrongBox, and what does Samsung's attestation chain look like?
- Is Nearby Connections for Swift officially supported on macOS (the Swift guide states neither status nor macOS)?
- Is `App Attest isSupported` true on an Apple silicon Mac?

---

## Conclusions

**Three most promising opportunities**
1. Hardware-protected identity key (Secure Enclave, StrongBox).
2. Android key attestation verified by the Mac during pairing.
3. Optional "same Google account" signal bound by nonce to the pairing transcript — only as a
   complement to the SAS.

**Three misconceptions / dead ends**
1. "Same Google account = trusted device": an attacker with the account can mint valid tokens on any device.
2. Cross device SDK (archived), Quick Share (no API), Nearby Messages (shut down).
3. FCM, Play Integrity, App Attest, passkeys as help for local P2P: all need a backend; FCM does not work on macOS.

**Single best next experiment:** E1 — it decides whether architecture 2 makes sense without a
backend. If security were the only criterion, E2 is cheaper with a more certain benefit.

**Verified / reasoned / open**
- **Verified:** Credential Manager replaces legacy Google Sign-In; `sub` is the stable identifier,
  email must not be used; Google describes ID-token verification server-side via JWKS; GoogleSignIn
  supports macOS; Cross device SDK is archived; FCM is not on macOS; Play Integrity and App Attest
  need a server; key attestation should be verified off the attested device with CRL checks;
  ANDROID_ID is scoped to signing key × user × device since Android 8 and survives reinstall.
- **Reasoned:** architecture 1 now, 2 optionally after E1, 3 not.
- **Hypotheses:** local peer verification of tokens, Nearby Android ↔ macOS interop, StrongBox on the
  S23, Secure Enclave without entitlements, App Attest on the M4.

---

## Sources (checked 2026-10-13)
- [Credential Manager – Sign in with Google](https://developer.android.com/identity/sign-in/credential-manager-siwg)
- [SIWG implementation (nonce, verification)](https://developer.android.com/identity/sign-in/credential-manager-siwg-implementation)
- [Migrate from legacy Google Sign-In](https://developer.android.com/identity/sign-in/legacy-gsi-migration)
- [Verify the Google ID token](https://developers.google.com/identity/gsi/web/guides/verify-google-id-token)
- [GoogleSignIn-iOS](https://github.com/google/GoogleSignIn-iOS), [nonce PR #402](https://github.com/google/GoogleSignIn-iOS/pull/402)
- [google/nearby](https://github.com/google/nearby), [connections README](https://github.com/google/nearby/blob/main/connections/README.md), [discussion #2447](https://github.com/google/nearby/discussions/2447)
- [Nearby Connections overview](https://developers.google.com/nearby/connections/overview), [Swift get started](https://developers.google.com/nearby/connections/swift/get-started)
- [Cross device SDK repository](https://github.com/google/cross-device-sdk), [2022 announcement](https://android-developers.googleblog.com/2022/07/announcing-cross-device-SDK-Developer-Preview-for-Android.html)
- [Quick Share help](https://support.google.com/android/answer/9286773?hl=en)
- [Key attestation](https://developer.android.com/privacy-and-security/security-key-attestation)
- [Android 8.0 behaviour changes (ANDROID_ID)](https://developer.android.com/about/versions/oreo/android-8.0-changes)
- [DCAppAttestService](https://developer.apple.com/documentation/devicecheck/dcappattestservice)
- [Play Integrity](https://developer.android.com/google/play/integrity/overview)
- [Firebase Apple platform support](https://firebase.google.com/docs/ios/learn-more)
- [Passkeys on Android](https://developer.android.com/identity/passkeys)
- [Spotify Connect ZeroConf](https://developer.spotify.com/documentation/commercial-hardware/implementation/guides/zeroconf)
