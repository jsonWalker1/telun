# Limiting use of the hardware identity key: design (not implemented)

Date: 2026-12-07. Design and decisions only. No source, test, config or build change; nothing implemented; no commit. Sources: the audits in this folder (`HW_IDENTITY_KEY_AUDIT.md`, `SECRET_LIFETIME_AND_KEYCHAIN_ACCESS_AUDIT.md`), a UX design consultation and a security review (both run on the owner's request; model output, not a human review). Labels: VERIFIED IN SOURCE / DOCUMENTED PLATFORM CAPABILITY / INFERENCE / UNKNOWN.

## 1. Goal and problem
Today the app (or any code running as the app) can make the hardware sign at any time, without limit and without the user knowing. Mac key: `.privateKeyUsage` only, `AfterFirstUnlockThisDeviceOnly` (IdentityKey.swift:73-84). Android key: no user-authentication requirement. Hardware protects against **export**, not against **use** (VERIFIED IN SOURCE). Owner goal: the authorization to sign has a limited validity and the user is not bothered.

## 2. Owner decisions (2026-12-07)
1. Validity **12 hours**, started by the user's real authentication, not extended by use.
2. Android: **biometric**; if the user has only a PIN, the PIN.
3. Mac: owner agrees with the security review's recommendation (section 4), subject to a human cryptographic review of the credential.
The owner said "I agree with everything" to the summary of both consultations; the open points in section 7 are still undecided.

## 3. Windows model (UX consultation)
- "Session after unlock": the right to sign is renewed by the user's real unlock; reconnects are silent while it holds, also with a locked screen. Rejected: fixed daily window, per-network, per-signature.
- Expiry shows a neutral state "Waiting for unlock" (lock icon, text form for VoiceOver/TalkBack), not "Disconnected"; one action (unlock), reconnect then happens by itself; Android: one quiet notification only when something is waiting (call, clipboard, file). Pending events must not be lost.
- Never a prompt on a locked or sleeping Mac; only the system prompt, never a custom "Allow?" dialog; no UI switch to turn the check off.
- Worst failures: silent night expiry or expiry in a call; prompt fatigue.

## 4. Security review verdicts (INFERENCE unless marked)
| Option | Verdict |
|---|---|
| Mac: app-level 12 h grant alone | Hygiene only. Code running as the app can skip the check and call the enclave directly. **Must not be documented as a security boundary** |
| Mac (a): `.userPresence` on the identity key | REJECT for this goal (breaks silent background reconnects); optional "strict mode" |
| Mac (b): separate enclave "grant key" with `.userPresence`, signing a time-limited credential the peer verifies | SHIP WITH CHANGES. Only option keeping silent reconnects. Limits time, not scope inside the window |
| Android: hardware-enforced authentication validity | SHIP WITH CHANGES |

Credential (b), minimum content: both device ids, fingerprint of the Mac identity key, fingerprint of the grant key, notBefore/notAfter (at most 12 h). The grant public key is pinned **at pairing**. The **peer** measures time with its own clock from first receipt; the Mac's clock is not trusted; the peer rejects a handshake after expiry. Use `.userPresence`, not `.biometryCurrentSet`. **Needs human cryptographic review** (credential and its binding to the handshake).

## 5. Rules for revocation and expiry
- Unlocking or logging in to the Mac revokes nothing, and must not start the window by itself (an app can fake it); the window starts with the user's authentication (grant-key prompt) triggered from visible UI.
- Revocation = expiry, explicit forget/unpair, trust removal on the peer. Lock, sleep, network change do not shorten the window.
- After expiry: no new handshake, reconnect or resume. No Touch ID prompt in the middle of a call or transfer; the prompt appears on the user's action or at the next UI open.
- A live session: an active call or file transfer finishes, then the session closes; idle channels close at expiry; sensitive capabilities (KVM, screen share) are not renewed without a new grant. The exact grace length is the owner's decision (open).

## 6. Android specifics
- minSdk is 26 (`android/app/build.gradle.kts:44`, VERIFIED). `setUserAuthenticationParameters` (biometric vs device credential) is API 30+; below it only the deprecated `setUserAuthenticationValidityDurationSeconds` (no type choice) (DOCUMENTED PLATFORM CAPABILITY).
- Every real unlock renews the window; it is "12 h of an idle phone", which matches the intent.
- Smart Lock, trusted places and weak biometrics (e.g. Samsung face) may not create an authentication token: after 12 h the key may be unusable to an active user (UNKNOWN: verify on the S23).
- After expiry the signing throws `UserNotAuthenticatedException`; reconnect/BLE/TLS must treat it as the state "waiting for unlock", not as an error or a retry loop.
- Removing the screen lock permanently invalidates the key (`KeyPermanentlyInvalidatedException`): detect it, offer re-pair; the peer never accepts a new key silently. Without a secure lock screen such a key cannot be created: UX must decide (block, or explicitly show "unrestricted").
- Recommended `setInvalidatedByBiometricEnrollment(false)` for the identity key; behaviour with device-credential combinations: UNKNOWN.
- Verify enforcement with `KeyInfo.isUserAuthenticationRequirementEnforcedBySecureHardware`.
- A new key means re-pairing. The installed debuggable build bypasses all of this through adb/`run-as`; the protection is meaningful for release builds only.

## 7. Open decisions and unknowns
- Grace length for a running call/transfer after expiry (owner).
- Mac: whether the Mac also enters a strict mode (a) as an option (owner).
- Whether LocalAuthentication reuse (about 300 s, third-party source and Apple docs) applies to Secure Enclave signing: **partly answered by M7/M7d (sections 13, 13.1, one Mac, n=1 per run): reuse across processes was observed for at least 120 s and a prompt appeared by +200 s; the exact length and the +290 s anomaly stay UNKNOWN.** See `MAC_KEY_AUTH_LAB_PROTOCOL.md`.
- Whether macOS `WhenUnlocked` really denies key use while locked: **answered by M8 (section 14): observed denial after a grace period** (corrected bound: at least 9 s and under 25 s, see the protocol).
- Samsung behaviour of biometric vs device credential, weak biometrics, Smart Lock, enrollment change, lock removal: UNKNOWN, hardware test (qa-engineer scenarios).
- JSSE signing at expiry in the TLS spike: UNKNOWN (SP-03).
- Design of the credential: needs human cryptographic review.

## 8. Interaction with TLS (SP-03)
The TLS identity key must be created with this policy from the start; changing the policy later means a second re-pair. SP-03 and this design should be decided together.

## 9. Not done
No code, no test, no key change, no re-pair. A qa-engineer test plan (Samsung scenarios) and a UX check of the expiry/re-pair screens are suggested follow-ups; neither has been started.

## 10. UX specification (ux-designer consultation, 2026-12-07; model output, not implemented)
Strings below are samples; the product name is **Telun** (one sample string of the consultation said "Bridgey" and is corrected here). The glossary was not read: check terms.
- **"Waiting for unlock" / "Čeká na odemknutí":** neutral state (lock icon, not an error, not "Disconnected"), text form for VoiceOver/TalkBack, announced once. Android: one button "Unlock" starting the system prompt, reconnect then happens by itself; one quiet notification (low importance, no sound) only when something waits (call, clipboard, file), cancelled after unlock. Mac: a row in the menu bar/notch panel with "Unlock…", secondary colour, no pop-up, no sound; the Mac never starts the prompt by itself. Pending items are not lost: a call shows as missed with a note, clipboard and files queue and send after unlock; the queue has an age and size limit and the user sees what expired.
- **Key invalidated (Android; lock removed or key unusable):** card "Pairing needs to be renewed" / "Párování je třeba obnovit" with "Pair again". The Mac shows "Phone's key changed" and never accepts a new key silently; a new pair needs the normal QR verification and then replaces the old pair; "Forget" stays available.
- **No screen lock on Android:** recommended to **block pairing** and offer "Open Settings" (`ACTION_SECURITY_SETTINGS`), not to show an "unrestricted" mode (two states would teach users to ignore the warning). "Set a screen lock first" / "Nejdřív nastavte zámek obrazovky".
- **Mac Touch ID prompt:** only after a visible user action ("Unlock…", opening the panel in the waiting state, direct pairing); always the system prompt (LocalAuthentication with password fallback), never a custom "Allow?" dialog. Never on a locked/sleeping Mac, screen saver, during a call or transfer, in the background, at unlock/login, or from a timer or network event. Cancelled prompt is not an error. Reason text: "Unlock the connection to your phone".
- **Expiry during a call or transfer:** the call/transfer finishes, then the connection moves to "Waiting for unlock"; KVM and screen share close at expiry. One sentence: "Your unlock has expired. We'll finish the call and transfer, then the connection will wait for unlock." Suggested cap on the grace: 30 minutes (owner decision, open).
- **Setting for the 12 h:** none; an informative line only ("Unlock lasts 12 hours"). A later optional "strict mode" on the Mac (option (a)) is a separate choice, not a length selector.
- UX decisions still owed by the owner: grace cap for a running call/transfer and whether KVM/screen share close at once; Android without a screen lock (block, recommended) and the API 26-29 case where biometric and PIN cannot be chosen separately.

## 11. Test plan (qa-engineer consultation, 2026-12-07; all `designed`, nothing run)
Legend: N non-destructive; S safe only on a throwaway spike key alias; D destructive for the live pair (key gone or re-pair needed). **Principle:** destructive tests are never run on the live pair unless the owner knowingly accepts a re-pair. Most section 7 unknowns can be answered **before** any implementation with a throwaway spike app on the S23 and the Mac using its own test key alias and no pairing (who builds the spike: implementation decision, open). The Samsung night mode (about 01:00-07:20 cuts TCP and BLE) confounds an overnight test.

Android (S23 Ultra):
| ID | What | Expected | Type |
|---|---|---|---|
| A1 | key with `setUserAuthenticationParameters(43200, BIOMETRIC_STRONG|DEVICE_CREDENTIAL)`; read `KeyInfo.isUserAuthenticationRequirementEnforcedBySecureHardware` | `true`; if `false` the model has no hardware guarantee | N (S) |
| A2 | sign right after unlock, after 1 min, after 5 min | passes in the whole window | N |
| A3 | unlock by weak biometric (face), sign | record whether an auth token exists | N (S) |
| A4 | Smart Lock (trusted place/device/on-body), sign | probably no token: an active user may be stuck after 12 h | N (S) |
| A5 | sign at T-5 s and T+5 s (copy key with 60 s window) | OK before; exactly one `UserNotAuthenticatedException` after, no retry loop, state "waiting for unlock" | N (S) |
| A6 | lock the phone, let the window expire; watch TCP/BLE/TLS reconnect | maps to "waiting for unlock", no retry load, resumes after unlock, no lost events | N |
| A7 | call/transfer running at expiry | finishes; no new handshake; no prompt | N (S) |
| A8 | add a fingerprint | key stays valid with `setInvalidatedByBiometricEnrollment(false)` | S (live: D) |
| A9 | remove one fingerprint, not all | key stays valid (combination with device credential UNKNOWN) | S |
| A10 | remove the screen lock | key irreversibly invalid; app detects and offers re-pair; peer never accepts a new key silently | S (live: D) |
| A11 | PIN-only user | works via `DEVICE_CREDENTIAL`; also check API 26-29 branch | S |
| A12 | reboot inside the window | no signing before first unlock; new window after; key survives | N |
| A13 | phone time +13 h / -13 h | document whether hardware or wall clock is enforced | S |

Mac:
| ID | What | Expected | Type |
|---|---|---|---|
| M1 | grant prompt from visible UI vs from the background | prompt only from UI; background cannot obtain a grant | N (S) |
| M2 | locked Mac, grant expires | no prompt; state "waiting for unlock" | N |
| M3 | expiry mid-call | call finishes; no prompt; new handshake refused | N (S) |
| M4 | Mac clock +13 h / -13 h, peer clock separately | the peer's clock from first receipt decides | S |
| M5 | sleep/wake in and after the window | window continues (peer measures); no prompt by itself | N |
| M6 | clamshell without Touch ID | password fallback from visible UI; none without display | S |
| M7 | LocalAuthentication reuse (about 300 s) for Secure Enclave signing: two signatures in short succession | record whether the second one prompts again; decides whether option (b) works as described | S |
| M8 | `WhenUnlocked` on a locked Mac | record whether key use fails | S |

Protocol/negative tests (unit, vector replay; each negative ends in a specific rejection): P1 expired by the peer clock; P2 not yet valid; P3 wrong device ids; P4 wrong Mac key fingerprint; P5 wrong grant key / not the one pinned at pairing; P6 replay to another pair; P7 longer than 12 h; P8 missing credential (no fallback to the old handshake); P9 valid credential accepted (positive control); P10 boundary 12 h and 12 h + 1 s, peer clock jump inside the window; P11 invalid signature, truncated or corrupt credential. These do **not** prove the security of the scheme or its binding to the handshake: that is the human cryptographic review.

Order: (1) N on a spike alias (A1-A5, A11, M1, M2, M7, M8); (2) P1-P11; (3) N on a real integration (A6, A7, A12, M3, M5); (4) S/D last (A8-A10, A13, M4, M6), never on the live pair without consent. First five: A1, A3+A4, M7, P1-P9, M2. Blockers: a spike app with a test alias and a peer-clock harness (implementation decision); the grace length (A7, M3).

## 12. Android spike results (VERIFIED ON DEVICE, 2026-12-07, S23 Ultra `SM-S918B`, API 37)
Spike: `experiments/hw-key-auth-spike/` (own applicationId `dev.bridgey.keyspike`, own alias `telun.spike.auth.v1`, no pairing, no Telun code, Telun untouched at `0.6.0-rc.3+g32ca147`). Key: EC P-256, SIGN, SHA-256, `setUserAuthenticationParameters(60, BIOMETRIC_STRONG|DEVICE_CREDENTIAL)`, `setInvalidatedByBiometricEnrollment(false)`. Driven over ADB by the assistant; unlocks done by the owner. Logs: logcat tag `KeySpike`. Window 60 s (not 12 h); the 12 h value is not tested, only assumed to behave the same.

| Test | Result |
|---|---|
| A1 KeyInfo | `securityLevel=1` (TRUSTED_ENVIRONMENT), `insideSecureHardware=true`, `userAuthRequired=true`, **`enforcedBySecureHardware=true`**, `validitySeconds=60`, `authType=3` (biometric strong + credential), `invalidatedByEnrollment=false` |
| A5 negative control | sign without a recent authentication: `UserNotAuthenticatedException` |
| A5 expiry | after a system prompt (fingerprint, 21:32:12) signing passed until +57 s and failed from +62 s; one exception per attempt, no retry loop in the spike |
| A6 | the signing timer kept running with the screen off; expiry is independent of lock state and ends with the same clean exception |
| A2 | a normal keyguard unlock **renews the window without any prompt** (first sign after `USER_PRESENT` passed within about 50 ms-2 s) |
| A3 | **unlock by face does not renew it**: `USER_PRESENT` at 21:35:51, all signs failed afterwards (weak biometric; the key requires strong or credential) |
| A11 (PIN) | unlock by PIN renews it (21:36:37, sign OK about 2 s later) |
| Fingerprint | unlock by fingerprint renews it (21:37:19, signs OK) |
| A4 Smart Lock | not tested (owner not using it / not confirmed) |
| Not run | A7 (call mid-expiry, needs implementation), A8-A10 (change fingerprint, remove lock: would alter the owner's phone security), A12 (reboot inside window), A13 (clock change), PIN-only user |

Consequences (INFERENCE from these measurements):
- The Android half of the design is feasible with the S23: hardware-enforced (`enforcedBySecureHardware=true`), and the window is renewed by the user's normal unlock (fingerprint or PIN), as the design intends.
- **Face unlock does not count.** A user who unlocks only by face will be asked for the fingerprint or PIN once per 12 h; UX must plan for "Waiting for unlock" with a prompt that accepts strong biometrics or PIN, and the copy must not say "unlock your phone" when face unlock does not suffice (say "unlock with fingerprint or PIN").
- Tested with a 60 s window; the exact expiry (about 60 s after the authentication) matches the documented validity.
- Session grant of the owner's decision "12 h" for Android is therefore realisable with the key policy tested here; the open items are Smart Lock (A4), reboot (A12), clock change (A13).

### 12.1 Android follow-up (2026-12-07, later)
| Test | Result |
|---|---|
| A12 reboot | key survived (`key exists=true`), `KeyInfo` unchanged; the first PIN unlock after boot started a window and a sign 5 s later passed (`SIGN OK`). Before the first unlock the spike (credential-encrypted storage) cannot run at all, so "no signing before first unlock" holds trivially for an app without Direct Boot support. Telun's own identity key also loaded after the same reboot (`IDENTITY loaded securityLevel=TRUSTED_ENVIRONMENT created=false`) |
| A13 clock change | **NOT TESTED:** the ADB shell lacks `SUGGEST_MANUAL_TIME_AND_ZONE` (`SecurityException`), the clock was never changed (checked: unchanged, automatic time re-enabled). Can only be done by hand in Settings. UNKNOWN whether the window follows the wall clock |
| A4 Smart Lock, A7, A8-A10, PIN-only user | not run (not available or would change the owner's lock/fingerprints) |

## 13. Mac spike M7 (VERIFIED ON DEVICE, 2026-12-07, `Mac16,13`, macOS 27.0.1; assistant-run, owner touched Touch ID)
Throwaway CLI tools in the scratchpad (not in the repo, no Keychain item, no Telun code): a Secure Enclave P-256 key created in memory with `[.privateKeyUsage, .userPresence]`, `WhenUnlockedThisDeviceOnly`, signing with CryptoKit. Duration of a call is the only signal of a prompt (a prompt takes seconds, a plain enclave sign 0.01 s, a key load about 1.1 s).

| Run | Result (seconds per call) |
|---|---|
| M7 A: same key object, default context, two signs 3 s apart | #1 3.21 s (prompt), #2 **0.01 s**: second sign without a prompt although no reuse duration was set |
| M7 B: same key object, `touchIDAuthenticationAllowableReuseDuration=300` | #1 5.03 s, #2 and #3 0.01 s |
| M7b C2: key reloaded from `dataRepresentation` with a NEW context (reuse 300), 3 s after C1 | 1.12 s (no prompt observed by duration) |
| M7b C3: same, new context reuse 0 | 1.31 s |
| M7b C4: `ctx1.invalidate()` then sign with the old key object | **error** `CryptoTokenKit -2 "LAContext.externalizedContext failed"`: invalidating the context kills the key object's use |
| M7b C5: reloaded with NO context | 1.11 s (no prompt by duration) |
| M7c: authenticate at T0, then fresh load without context at +31 s, +125 s | 3.65 s and 3.01 s (longer than a plain load, possible prompts; the owner's report of what was displayed is pending); at +311 s the sign did **not** return (waiting for a prompt that was not answered; run killed by the 420 s limit): consistent with the documented 5 minute cap but not proven (no human at the screen) |

Findings:
- **Authentication is bound to the `LAContext` object, not to a clock:** while the key object (and its context) stays alive in the process, further signs need no new prompt, with or without a configured reuse duration (M7 A, B). Closing the window therefore needs `invalidate()` of the context, which the app itself controls.
- Within seconds of a successful authentication a freshly loaded key also signed without a visible prompt (C2, C3, C5): authentication is shared across contexts for a short time (consistent with the documented reuse; exact length: UNKNOWN, between about 6 s and 311 s from these runs).
- Consequence for option (b) and for the 12 h goal: a hardware-enforced window on the Mac is **minutes at most** (documented cap 300 s), not hours. A 12 h window on the Mac needs the grant key plus credential model (option (b)): the grant key must be authenticated with `.userPresence` once per 12 h, and the credential it signs is checked by the peer. A long-lived authenticated `LAContext` in the app would silently give unlimited use to any code in the process (the owner's concern).
- An app that holds an authenticated `LAContext` lets any code in that process sign. Keep the context short-lived and invalidate it after each use.

### 13.1 M7d: how long does the Mac's authentication stay shared (VERIFIED ON DEVICE, 2026-12-08, same Mac)
Method: one process authenticated once (Touch ID, key created with `.userPresence`, `.privateKeyUsage`, `WhenUnlockedThisDeviceOnly`) and wrote the key reference to a temp file, then exited; at fixed marks after the authentication a **separate new process** loaded that reference with no `LAContext` and signed; a probe not returning within 4 s was killed and counted as BLOCKED (a prompt was waiting). The temp file was deleted at the end. Owner asked to touch only the first prompt.

| Mark after authentication | Result |
|---|---|
| +10 s, +30 s, +60 s, +120 s | SIGNED (no prompt) |
| +200 s | BLOCKED (prompt) |
| +290 s | SIGNED: **unexplained**; most likely the owner answered a prompt during the probe (the owner was instructed to touch only once, but the probes show a prompt before and after); not a reliable data point |
| +310 s, +330 s | BLOCKED (prompt) |

Reading: authentication done by one process was reused by another new process for at least 120 s (no context, no reuse duration set); a prompt was required by +200 s. The documented cap is 300 s; the measured window ends somewhere between 120 s and 200 s, with one unexplained point. UNKNOWN: the exact length, and whether it depends on the system (the probes were not timed per call). Consequence for the design is unchanged and now measured: **a hardware-enforced window on the Mac is a couple of minutes, not 12 h**, and any process of the same user holding the key reference can use it inside that window without a new prompt. Option (b) (grant key plus a peer-verified credential) stays the only way to a 12 h window.

## 14. Mac spike M8: key use on a locked Mac (VERIFIED ON DEVICE, 2026-12-08, `Mac16,13`, macOS 27.0.1)
Method: two throwaway Secure Enclave keys created in memory, both with `.privateKeyUsage` only (no user presence): one `WhenUnlockedThisDeviceOnly`, one `AfterFirstUnlockThisDeviceOnly` (the class Telun uses). Every 8 s a separate process loaded each key from its reference and signed, logging the screen-lock state (`CGSSessionScreenIsLocked`). The owner locked the Mac with Ctrl+Cmd+Q, waited about 60 s and unlocked by Touch ID/password. Temp files deleted at the end.

| Phase | WhenUnlocked | AfterFirstUnlock |
|---|---|---|
| unlocked | sign OK | sign OK |
| locked, first two probes (18:49:54 and 18:50:03; the lock happened between 18:49:46 and 18:49:54) | sign OK | sign OK |
| locked, from about 17 s on (until unlock, about 50 s) | **ERROR** `-25308 unable to sign digest` (`AKSError -536870174`) at every probe | sign **OK** at every probe |
| after unlock | sign OK | sign OK |

Findings:
- `WhenUnlocked` really denies key use on a locked Mac, after a short grace period after locking. **Correction (2026-12-08):** the earlier text said "roughly 15-20 s"; the data only bound the grace to at least 9 s and under 25 s (last OK 18:50:03, first error 18:50:11, lock between 18:49:46 and 18:49:54); UNKNOWN whether the grace is fixed. The UNKNOWN in section 7 is closed.
- `AfterFirstUnlock` (Telun's current class, IdentityKey.swift:77) keeps signing while the Mac is locked, as intended for background reconnects, and therefore also for any code that holds the key reference.
- Consequence: switching the identity key to `WhenUnlocked` would hard-stop signing on a locked Mac (no reconnect, no continuity features while locked), which is the opposite of the product's background behaviour; it is a trade-off, not a free hardening. Together with M7 (section 13): on the Mac the hardware offers only (i) a window of minutes after a Touch ID, (ii) "only while unlocked", or (iii) unlimited after first unlock; a 12 h window needs the grant key plus credential design.

Not run, cannot be run before an implementation exists: M1-M6 (prompt only from visible UI, no prompt on locked Mac, expiry mid-call, peer clock skew, sleep/wake, clamshell fallback). Android A7 as well.
